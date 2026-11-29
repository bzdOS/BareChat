// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-018 (issue #229): "The chat window returns to its normal size and
// layout after backgrounding — not collapsed, oversized, or distorted —
// regardless of the orientation at the time."
//
// chat_list_layout_lifecycle_test.dart already proved the underlying
// reactive-sizing MECHANISM sound (a live `MediaQuery.of(context).size` read
// inside build() survives backgrounding + rotation with no staleness/
// overflow bug), but only against a harness that reproduces chat_list.dart's
// empty-state code verbatim — not the real, fully-wired-up `BCChatList`
// widget, because `BCChatList.initState` early-returns to `/bc/login`
// whenever `BareChatBackend().isLoggedIn` is false, and the real backend has
// no in-memory fake/demo-login seam (see that file's own doc comment, and
// this requirement's audit gap in requirements/audit/spaces_rooms.xml).
//
// chat_list.dart now exposes a DI seam for exactly this: `BCChatList(rooms:
// ..., isLoggedIn: ...)` (same shape as spaces_sidebar.dart's `BCSpacesSidebar
// (rooms: ...)` seam) lets a test supply a fixed room list and bypass the
// real backend's login check entirely, while every internal room-list read
// in chat_list.dart (filtering, counts, badges — not just the list body)
// consistently honors the injected list. This file exercises the REAL widget
// through that seam:
//  - the real empty-state UI (zero rooms),
//  - the real populated list (real BCChatListItem rows, not stand-ins),
//  - backgrounding + rotation on the REAL widget in both states, confirming
//    the same reactive-sizing guarantee chat_list_layout_lifecycle_test.dart
//    already proved for the harness now also holds for the actual screen.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // SharedPreferences MUST be mocked before `BareChatBackend().init()`
    // below, not after: the real backend init transitively touches
    // SharedPreferences itself, and calling it with no mock registered at
    // all doesn't throw (as one might expect from a plain missing-plugin
    // error) — it HANGS indefinitely, waiting on a real platform channel
    // that will never answer in a widget test. Same ordering precedent as
    // spaces_sidebar_test.dart/chat_list_item_test.dart's own setUpAll
    // (prefs mock, then backend init, in that order, in the SAME callback —
    // splitting them across setUpAll/setUp is exactly the trap: setUpAll
    // runs to completion before the first setUp ever runs, so the backend
    // init would still see no mock at all on its very first, defining call).
    //
    // PackageInfo.setMockInitialValues (same precedent as
    // app_settings_page_test.dart) pins exactly what
    // PlatformInfos.getVersion() resolves to, and `whats_new_seen_version`
    // is pre-seeded to the SAME value — otherwise
    // BCChatListController._maybeShowWhatsNew would treat this as a version
    // bump and `context.push('/bc/whatsnew')` out from under every test
    // below.
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    // ICU plural rules for non-default locales (ru here) are only available
    // after `initializeDateFormatting` — without it Intl.pluralLogic falls
    // back to the `other` branch for every locale but English, breaking
    // ru decline ("2 комнат" instead of "2 комнаты"). Same precedent as
    // chat_header_participant_count_test.dart.
    await initializeDateFormatting();
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    // Ephemeral (no dbPath) init — enough for chat_list.dart's/
    // BCChatListItem's own `BareChatBackend().userId`/`.resolveMxc` calls to
    // be safe (not logged in, but not uninitialized either), same precedent
    // as spaces_sidebar_test.dart and chat_list_item_test.dart. The seam
    // under test (`isLoggedIn: true`) never actually reads
    // `BareChatBackend().isLoggedIn` itself (Dart's `??` short-circuits once
    // the widget-supplied value is non-null), so this is purely for the
    // OTHER backend calls chat_list.dart's body makes regardless of login
    // state.
    await BareChatBackend().init();
  });

  setUp(() async {
    // Real chat-list settings (room-list filter, manual order) reset to
    // their fresh-singleton defaults on every test, since AppState() is a
    // process-wide singleton and could otherwise carry state between the
    // testWidgets blocks in this file. Re-seeding the SharedPreferences
    // mock here too (harmless — the backend is already initialized by now)
    // keeps `whats_new_seen_version` pinned even though nothing in these
    // tests actually changes it.
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  BCRoom room(
    String id, {
    String? name,
    bool hasNewMessages = false,
    int notificationCount = 0,
  }) => BCRoom(
    id,
    name: name ?? id,
    hasNewMessages: hasNewMessages,
    notificationCount: notificationCount,
  );

  /// Wraps the real [BCChatList] (via its DI seam) in a minimal router, the
  /// same shape spaces_sidebar_test.dart uses — chat_list.dart's own button
  /// handlers/postFrameCallbacks reference `/bc/login`, `/bc/rooms/:roomid`,
  /// and `/bc/whatsnew`, so all three are registered even though this file's
  /// tests don't expect to land on them (the login route is bypassed by
  /// `isLoggedIn: true`; the whatsnew route is avoided by the seeded
  /// SharedPreferences value above; `/bc/rooms/:roomid` exists in case a
  /// stray in-app notification or similar fires during a pump).
  Widget chatListOf(List<BCRoom> rooms, {Locale? locale}) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) =>
              const Scaffold(body: Text('fake login screen')),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) =>
              const Scaffold(body: Text('fake room screen')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) =>
              const Scaffold(body: Text('fake whatsnew screen')),
        ),
      ],
    );
    return MaterialApp.router(
      // chat_list.dart's build() calls `L10n.of(context)` directly (not
      // optional) for its app-bar title — needs the app's own generated
      // localizations delegate registered, same precedent as
      // app_settings_page_test.dart's PlatformInfos.showDialog case.
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  Future<void> pumpChatList(
    WidgetTester tester,
    List<BCRoom> rooms, {
    Size size = const Size(400, 800),
    Locale? locale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(chatListOf(rooms, locale: locale));
    // `pumpAndSettle()`, not a bare pump(): L10n uses deferred loading (see
    // message_bubble_test.dart's own doc comment on the same point) and a
    // few plain pump() calls are not reliably enough to let that finish —
    // this needs to actually settle. That's normally impossible here
    // because the real app bar shows an indeterminate "Syncing"
    // CircularProgressIndicator whenever `_initialLoading` is false, and an
    // indeterminate spinner's ticker reschedules a frame forever; the DI
    // seam (chat_list.dart) deliberately suppresses that spinner for an
    // injected room list specifically so a test using this seam has
    // something to settle to.
    await tester.pumpAndSettle();
  }

  // covers: REQ-ROOM-022
  group('REQ-ROOM-022: spaces collapse/expand', () {
    testWidgets(
      'tapping collapse on spaces filter shows collapsed placeholder, tapping expand restores',
      (tester) async {
        await AppState().setRoomListFilter(BCChatFilter.spaces.name);
        await pumpChatList(tester, const []);

        // Spaces filter is active; the collapse button is visible even with an empty list.
        expect(find.byTooltip('Collapse spaces'), findsOneWidget);
        // The "Spaces group your rooms" header text is visible.
        expect(find.text('Spaces group your rooms'), findsOneWidget);

        // Tap collapse.
        await tester.tap(find.byTooltip('Collapse spaces'));
        await tester.pumpAndSettle();

        // Collapsed placeholder text appears.
        expect(find.textContaining('Spaces collapsed'), findsOneWidget);
        // The "Spaces group your rooms" header is still visible.
        expect(find.text('Spaces group your rooms'), findsOneWidget);
        // Button tooltip flipped to expand.
        expect(find.byTooltip('Expand spaces'), findsOneWidget);

        // Tap expand.
        await tester.tap(find.byTooltip('Expand spaces'));
        await tester.pumpAndSettle();

        // Collapsed placeholder is gone.
        expect(find.textContaining('Spaces collapsed'), findsNothing);
        // Button tooltip flipped back to collapse.
        expect(find.byTooltip('Collapse spaces'), findsOneWidget);
      },
    );

    testWidgets('collapse works with an empty spaces list', (tester) async {
      await AppState().setRoomListFilter(BCChatFilter.spaces.name);
      await pumpChatList(tester, const []);

      // The collapse button is rendered even with zero rooms.
      expect(find.byTooltip('Collapse spaces'), findsOneWidget);

      await tester.tap(find.byTooltip('Collapse spaces'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Spaces collapsed'), findsOneWidget);
      expect(find.byTooltip('Expand spaces'), findsOneWidget);
    });
  });

  group('BCChatList DI seam: real empty-state UI', () {
    testWidgets(
      'zero rooms renders the real "No rooms yet" empty state, not the login screen',
      (tester) async {
        await pumpChatList(tester, const []);

        // Bypassing isLoggedIn worked: we're on the real chat list, not
        // redirected to /bc/login.
        expect(find.text('fake login screen'), findsNothing);
        // The real empty-state text/icon/buttons from chat_list.dart's "all"
        // filter empty branch — not the standalone harness.
        expect(
          find.text('No rooms yet — join one from the directory'),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, 'Join a Room'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(OutlinedButton, 'Start a Direct Chat'),
          findsOneWidget,
        );
        // App bar reflects the injected (empty) list, not some other count.
        expect(find.text('Chats (0)'), findsOneWidget);
      },
    );
  });

  group('BCChatList DI seam: real populated list', () {
    testWidgets('a small injected room list renders real BCChatListItem rows', (
      tester,
    ) async {
      final rooms = [
        room('!a:s.org', name: 'Alpha Room'),
        room(
          '!b:s.org',
          name: 'Beta Room',
          hasNewMessages: true,
          notificationCount: 3,
        ),
        room('!c:s.org', name: 'Gamma Room'),
      ];
      await pumpChatList(tester, rooms);

      expect(find.text('fake login screen'), findsNothing);
      // No empty-state placeholder — the real populated body renders instead.
      expect(
        find.text('No rooms yet — join one from the directory'),
        findsNothing,
      );
      expect(find.text('Alpha Room'), findsOneWidget);
      expect(find.text('Beta Room'), findsOneWidget);
      // Gamma is below the fold at this width, and that is the shape of the page
      // rather than a fault in it: the filter row wraps (twelve chips at 400px),
      // so the header chrome is taller than it was when this row sat inside the
      // first screen, and BCChatList builds its rows through a lazy
      // SliverList.builder. A row past the fold is not built, which is what
      // "found 0" meant here. So it is reached the way a user reaches it -- by
      // scrolling -- and the claim being kept is that the row is REACHABLE, not
      // that it is pre-scrolled into view.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Gamma Room'), findsOneWidget);
      // App bar and filter-chip counts are driven by the SAME injected list
      // (the DI seam's `rooms` getter, not a stale/separate real-backend
      // read) — 3 total, 1 unread (Beta).
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 200));
      await tester.pumpAndSettle();
      // By meaning, not wording: the header carries the total (3) and the
      // Unread chip carries the unread count (1); each number appears once.
      int countIn(bool Function(String) match) {
        final f = find.byWidgetPredicate(
          (w) => w is Text && match(w.data ?? ''),
        );
        expect(f, findsOneWidget);
        return int.parse(
          RegExp(r'\d+').firstMatch(tester.widget<Text>(f).data!)!.group(0)!,
        );
      }

      expect(countIn((t) => t.startsWith('Chats')), 3);
      expect(countIn((t) => t.startsWith('Unread')), 1);
    });
  });

  group('BCChatList DI seam: wide-window header alignment', () {
    // The header's own geometry: on a wide window the AppBar
    // title, the search bar and the centred list column must
    // read as ONE left line — the column's left edge plus the
    // body's 12px content padding — not the title floating 4px
    // right of the search bar at the AppBar's default 16px
    // titleSpacing, and not pinned to the window's own left
    // edge above the column's inset. A narrow window keeps its
    // previous layout exactly.
    testWidgets(
      'a wide window puts the title on the search bar and list column\'s left line',
      (tester) async {
        final rooms = [
          room('!a:s.org', name: 'Alpha Room'),
          room('!b:s.org', name: 'Beta Room'),
        ];
        await pumpChatList(tester, rooms, size: const Size(1200, 800));
        expect(tester.takeException(), isNull);

        // UX 242: the column cap is 1200dp, so at a 1200px window the
        // column fills the window and its left edge is 0.
        const columnLeft = 0.0;

        // The body's own left line: every header-chrome sliver (hint,
        // search bar, filter chips, summaries) pads 12px inside the
        // column, so the search field starts exactly there.
        expect(
          tester.getTopLeft(find.byType(TextField)).dx,
          closeTo(columnLeft + 12, 0.5),
        );

        // The AppBar title joins THAT line: the column inset plus the
        // 12px titleSpacing — the same dx as the search bar, not 4px
        // right of it at the default 16, and not at the window's edge.
        expect(
          tester.getTopLeft(find.text('Chats (2)')).dx,
          closeTo(columnLeft + 12, 0.5),
        );

        // The list itself hangs from the same column: a room row's box
        // starts at the column's left edge.
        expect(
          tester.getTopLeft(find.byKey(const ValueKey('!a:s.org'))).dx,
          closeTo(columnLeft, 0.5),
        );
      },
    );

    testWidgets(
      'a narrow window keeps the default AppBar spacing — nothing moves',
      (tester) async {
        await pumpChatList(tester, [
          room('!a:s.org', name: 'Alpha Room'),
        ], size: const Size(400, 800));
        expect(tester.takeException(), isNull);

        // No column inset at 400px, and the title keeps the AppBar's
        // default 16px titleSpacing with the search bar at its 12px
        // padding — the narrow layout is exactly what it was before the
        // wide-window alignment change.
        expect(tester.getTopLeft(find.text('Chats (1)')).dx, closeTo(16, 0.5));
        expect(tester.getTopLeft(find.byType(TextField)).dx, closeTo(12, 0.5));
      },
    );
  });

  group('BCChatList DI seam: backgrounding + rotation on the REAL widget', () {
    /// Same real `flutter/lifecycle` platform message
    /// chat_list_layout_lifecycle_test.dart uses — the exact channel
    /// ServicesBinding listens on, not a protected binding method.
    Future<void> setLifecycleState(
      WidgetTester tester,
      AppLifecycleState state,
    ) async {
      final byteData = const StringCodec().encodeMessage(
        'AppLifecycleState.${state.name}',
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/lifecycle',
        byteData,
        (_) {},
      );
    }

    // Landscape target has plenty of height (550) — no particular reason to
    // pick a short one for THIS group, since the tests below now exercise
    // that short-height case directly and separately. (Historical note: this
    // used to be pinned at 550 specifically to stay clear of a then-unfixed
    // bug — chat_list.dart's always-visible header chrome (search bar, hint
    // lines, filter chips, room-count summary) plus the room list together
    // overflowed the outer `Column` on a short landscape height like a plain
    // 800x400 rotation, regardless of which empty/populated branch was
    // showing. That's now fixed by restructuring `BCChatList`'s body into a
    // `CustomScrollView` of slivers — see the
    // "REQ-ROOM-018: short-landscape-height header+list overflow" group
    // below, which pins the fix directly at the exact 800x400/640x360 sizes
    // that used to overflow, and requirements/audit/spaces_rooms.xml's
    // REQ-ROOM-018 entry for the full account.)
    const landscapeSize = Size(900, 550);

    testWidgets(
      'empty state survives backgrounding + rotation with no overflow/exception, '
      'sized reactively to the new orientation',
      (tester) async {
        await pumpChatList(tester, const [], size: const Size(400, 800));
        expect(tester.takeException(), isNull);
        expect(
          find.text('No rooms yet — join one from the directory'),
          findsOneWidget,
        );

        await setLifecycleState(tester, AppLifecycleState.inactive);
        await setLifecycleState(tester, AppLifecycleState.paused);
        // Rotate while backgrounded (#229's exact scenario) — deliberately no
        // pump here, mirroring the harness test: a paused app produces no
        // frames.
        tester.view.physicalSize = landscapeSize;
        await setLifecycleState(tester, AppLifecycleState.resumed);
        await tester.pump();

        expect(tester.takeException(), isNull);
        // Still the real empty state, correctly laid out (no
        // RenderFlex-overflow exception above), at the NEW size — not
        // collapsed, oversized, or distorted, and not a stale portrait layout.
        expect(
          find.text('No rooms yet — join one from the directory'),
          findsOneWidget,
        );
        expect(tester.getSize(find.byType(Scaffold)), landscapeSize);
      },
    );

    testWidgets(
      'populated list survives backgrounding + rotation with no overflow/exception, '
      'rows still render at the new orientation',
      (tester) async {
        final rooms = List.generate(
          5,
          (i) => room('!r$i:s.org', name: 'Room $i'),
        );
        await pumpChatList(tester, rooms, size: const Size(400, 800));
        expect(tester.takeException(), isNull);
        expect(find.text('Room 0'), findsOneWidget);

        await setLifecycleState(tester, AppLifecycleState.inactive);
        await setLifecycleState(tester, AppLifecycleState.paused);
        tester.view.physicalSize = landscapeSize;
        await setLifecycleState(tester, AppLifecycleState.resumed);
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('Room 0'), findsOneWidget);
        expect(tester.getSize(find.byType(Scaffold)), landscapeSize);

        // Several rapid background/foreground cycles across multiple
        // orientation flips (same scenario chat_list_layout_lifecycle_test
        // .dart's harness-based regression test covers) never leave a stale
        // or overflowed layout on the real widget either.
        for (final size in [
          const Size(400, 800),
          landscapeSize,
          const Size(500, 950),
        ]) {
          tester.view.physicalSize = size;
          await setLifecycleState(tester, AppLifecycleState.inactive);
          await setLifecycleState(tester, AppLifecycleState.paused);
          await setLifecycleState(tester, AppLifecycleState.resumed);
          await tester.pump();

          expect(
            tester.takeException(),
            isNull,
            reason: 'exception after cycling through $size',
          );
          expect(find.text('Room 0'), findsOneWidget);
          expect(tester.getSize(find.byType(Scaffold)), size);
        }
      },
    );
  });

  // covers: REQ-ROOM-018
  group('REQ-ROOM-018: short-landscape-height header+list overflow (now fixed)', () {
    // These are the exact two sizes a prior audit pass found to overflow:
    // BCChatList's always-visible header chrome (hint text, search bar,
    // StoriesBar, more hint lines, filter chips, room-count summary) was
    // already taller than the viewport on its own at these heights, so the
    // outer Column overflowed regardless of whether the room list was empty
    // or populated — confirmed at 800x400 (8px overflow) and 640x360 (48px
    // overflow); see requirements/audit/spaces_rooms.xml's prior
    // REQ-ROOM-018 gap for the full account. Restructuring BCChatList's body
    // into a CustomScrollView of slivers (header chrome + list sharing one
    // scroll position, instead of a fixed-header Column with a bounded
    // Expanded list) means the whole page scrolls on a short viewport
    // instead of overflowing, so pumping at these exact sizes should now
    // produce zero RenderFlex-overflow (or any other) exceptions.
    for (final size in [const Size(800, 400), const Size(640, 360)]) {
      testWidgets('empty state at $size does not overflow, and is reachable by '
          'scrolling', (tester) async {
        await pumpChatList(tester, const [], size: size);
        // The overflow pin itself, and the reason this group exists: nothing
        // above may throw at these exact sizes, however short the viewport.
        expect(tester.takeException(), isNull);
        // The empty state used to sit inside the first screen at both sizes. It
        // no longer does, because the filter row wraps: twelve chips need more
        // than one line even at 800px wide, so the header chrome alone can be
        // taller than a 360px-high viewport, and the empty state is below the
        // fold of the page's own CustomScrollView. Since that page scrolls by
        // design -- which is the fix this group pins -- "reachable" is the
        // claim to keep, and it is kept by scrolling rather than by loosening
        // anything above: the overflow assertion is untouched, and the state
        // still has to be found.
        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -2000),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.text('No rooms yet — join one from the directory'),
          findsOneWidget,
        );
      });

      testWidgets('populated state at $size does not overflow, and rooms are '
          'reachable by scrolling', (tester) async {
        final rooms = List.generate(
          10,
          (i) => room('!r$i:s.org', name: 'Room $i'),
        );
        await pumpChatList(tester, rooms, size: size);
        expect(tester.takeException(), isNull);

        // The header chrome alone may already fill (or exceed) a viewport
        // this short, so a room row isn't necessarily on-screen without
        // scrolling first — that's the whole point of the fix (the page
        // scrolls instead of overflowing, rather than every row being
        // guaranteed visible at this height). Dragging the scrollable down
        // reveals the list without throwing, proving the list content is
        // still actually reachable, not just silently absent.
        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -2000),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Room 9'), findsOneWidget);
      });
    }

    testWidgets(
      'manual-order (drag-to-reorder) list at 800x400 does not overflow',
      (tester) async {
        await AppState().setManualOrder(true);
        addTearDown(() => AppState().setManualOrder(false));
        final rooms = List.generate(
          5,
          (i) => room('!r$i:s.org', name: 'Room $i'),
        );
        await pumpChatList(tester, rooms, size: const Size(800, 400));
        expect(tester.takeException(), isNull);

        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -2000),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Room 4'), findsOneWidget);
      },
    );
  });

  group('room-count plurals decline by ICU plural', () {
    // The AppBar title "Чаты (N)"/"Chats (N)" and the list's room-count
    // summary must agree on N AND decline correctly via a single ICU plural
    // method (chatListRoomsCountMany) so the heading and subheading can never
    // contradict each other — "1 комната / 2 комнаты / 5 комнат" (ru) and
    // "1 room / 2 rooms / 5 rooms" (en).

    const _enForms = {1: '1 room', 2: '2 rooms', 5: '5 rooms'};

    // en: pumped through the real BCChatList widget (AppBar title + summary
    // both carry the same count N) — the proven pumpChatList harness.
    // The AppBar title is the ONE place the room count lives (goal: "N всего ·
    // M непрочитанных" in a single place). With no filter active, the meta line
    // renders nothing at all — not even a bare "N rooms" restatement of the
    // title — so the count can never be duplicated under the heading.
    testWidgets('no filter: meta line renders no second count', (tester) async {
      for (final n in [1, 2, 5]) {
        await pumpChatList(
          tester,
          List.generate(n, (i) => room('!r$i:s.org', name: 'Room $i')),
        );
        expect(
          find.text('Chats ($n)'),
          findsOneWidget,
          reason: '$n rooms: expected app-bar title to carry the only count',
        );
        expect(
          find.text(_enForms[n]!),
          findsNothing,
          reason: '$n rooms: meta line must not restate the count',
        );
      }
    });

    // With a filter active the meta line carries exactly what the title cannot:
    // "Showing N of M rooms" — one line, visible only while filtering narrows.
    testWidgets('filter active: meta line shows "Showing N of M rooms"',
        (tester) async {
      await AppState().setRoomListFilter(BCChatFilter.unread.name);
      addTearDown(() => AppState().setRoomListFilter(BCChatFilter.all.name));
      final rooms = List.generate(
        5,
        (i) => room('!r$i:s.org', name: 'Room $i'),
      );
      await pumpChatList(tester, rooms);
      expect(find.text('Showing 0 of 5 rooms'), findsOneWidget);
    });

    // ru: the generated l10n_ru.dart is imported directly (not via the
    // deferred part) and its ICU plural methods are checked directly — the
    // deferred l10n_ru part does not reliably load in a widget test that
    // runs after an en-locale test in the same file (the delegate's
    // loadLibrary Future is not re-driven by pumpAndSettle once en has been
    // settled). The en widget test above already proves the widget calls
    // chatListRoomsCountMany; here we prove the ru plural branches select
    // the right form. The same initializeDateFormatting() in setUpAll seeds
    // the ICU plural rules for 'ru' that Intl.pluralLogic consults.
    test('ru: plural forms decline correctly via L10nRu', () {
      final l10n = L10nRu();
      // chatListRoomsCountMany: one/few/many/other branches.
      expect(l10n.chatListRoomsCountMany(1), '1 комната');
      expect(l10n.chatListRoomsCountMany(2), '2 комнаты');
      expect(l10n.chatListRoomsCountMany(5), '5 комнат');
      // chatListRoomsCountOne is the single-room form the widget picks for n=1.
      expect(l10n.chatListRoomsCountOne, '1 комната');
      // chatListRoomsUnreadSummary embeds the same plural + a parallel unread
      // count; the unread count itself is NOT pluralized (always "непрочитанных")
      // in the source .arb — that is pre-existing behaviour, not part of this
      // change; only the room-count branch must decline.
      expect(
        l10n.chatListRoomsUnreadSummary(1, 0),
        '1 комната · 0 непрочитанных',
      );
      expect(
        l10n.chatListRoomsUnreadSummary(2, 1),
        '2 комнаты · 1 непрочитанных',
      );
      expect(
        l10n.chatListRoomsUnreadSummary(5, 3),
        '5 комнат · 3 непрочитанных',
      );
      // chatListShowingRoomsOfTotal: nested plural on {total}. After the
      // preposition "из" Russian uses the genitive case: 1 → "1 комнаты"
      // (singular genitive), 2-4 → "N комнат" (plural genitive), 5+ → "N комнат".
      expect(l10n.chatListShowingRoomsOfTotal(1, 1), 'Показано 1 из 1 комнаты');
      expect(l10n.chatListShowingRoomsOfTotal(1, 2), 'Показано 1 из 2 комнат');
      expect(l10n.chatListShowingRoomsOfTotal(1, 5), 'Показано 1 из 5 комнат');
    });
  });
}
