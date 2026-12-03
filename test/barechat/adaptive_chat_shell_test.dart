// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for AdaptiveChatShell (REQ-MISC-003, FC #607 "A way to hide
// the side bar on the right"): BareChat had no sidebar/split-view concept at
// all before this — opening a room always replaced the whole screen. These
// tests lock down the gate this widget adds: the persistent room-list
// sidebar only ever appears when BOTH the "roomListSidebar" setting is on
// AND the viewport is at least [AdaptiveChatShell.wideBreakpoint] wide —
// every other combination must render exactly the [chat] widget passed in,
// unchanged, so narrow-screen/default behavior never regresses.
//
// The real sidebar content is BCChatList, which needs a live backend and
// isn't the point of this test — a lightweight `chat` placeholder is used
// instead, since AdaptiveChatShell's own job is purely the layout decision.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/fold_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/adaptive_chat_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // AppState() is a process-wide singleton whose in-memory `_doubles`
    // cache isn't reset by `SharedPreferences.setMockInitialValues` alone
    // (that only clears the mocked persistence layer) — reset the resize
    // target explicitly so each test starts from a known width regardless
    // of what an earlier test in this file left it at. Runs before each
    // test's own body, so a test that wants a different starting width
    // (e.g. simulating a previously-persisted value) can still set one
    // afterward, before pumping the widget.
    await AppState().setDouble(
      SettingKeys.sidebarWidth,
      AdaptiveChatShell.defaultSidebarWidth,
    );
    // FoldState.current is a process-wide static too (REQ-PLAT-039) — reset
    // so a fold signal injected by one test never leaks into the next.
    FoldState.resetForTest();
  });

  Future<void> pump(
    WidgetTester tester, {
    required bool enabled,
    required Size size,
  }) async {
    await AppState().setBool(SettingKeys.roomListSidebar, enabled);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: AdaptiveChatShell(
          chat: Container(key: const Key('chat-content')),
          // The real sidebar is BCChatList, which needs a live backend this
          // sandbox doesn't have — see AdaptiveChatShell's `sidebar` DI seam.
          sidebar: Container(key: const Key('sidebar-content')),
        ),
      ),
    );
    await tester.pump();
  }

  group('AdaptiveChatShell', () {
    testWidgets(
      'setting off + wide screen: renders chat unchanged, no sidebar',
      (tester) async {
        await pump(tester, enabled: false, size: const Size(1400, 900));

        expect(find.byKey(const Key('chat-content')), findsOneWidget);
        expect(find.byKey(const Key('sidebar-content')), findsNothing);
        expect(find.byType(VerticalDivider), findsNothing);
      },
    );

    testWidgets(
      'setting on + narrow screen: renders chat unchanged, no sidebar',
      (tester) async {
        await pump(tester, enabled: true, size: const Size(400, 800));

        expect(find.byKey(const Key('chat-content')), findsOneWidget);
        expect(find.byKey(const Key('sidebar-content')), findsNothing);
        expect(find.byType(VerticalDivider), findsNothing);
      },
    );

    testWidgets(
      'setting on + wide screen: shows a persistent sidebar alongside the chat',
      (tester) async {
        await pump(tester, enabled: true, size: const Size(1400, 900));

        // Both the sidebar and the chat content are present at once — the
        // whole point of a persistent split view instead of one replacing
        // the other.
        expect(find.byKey(const Key('chat-content')), findsOneWidget);
        expect(find.byKey(const Key('sidebar-content')), findsOneWidget);
        expect(find.byType(VerticalDivider), findsOneWidget);
      },
    );

    testWidgets('exactly at the breakpoint counts as wide', (tester) async {
      await pump(
        tester,
        enabled: true,
        size: Size(AdaptiveChatShell.wideBreakpoint, 900),
      );

      expect(find.byType(VerticalDivider), findsOneWidget);
    });

    testWidgets('just under the breakpoint falls back to unchanged chat', (
      tester,
    ) async {
      await pump(
        tester,
        enabled: true,
        size: Size(AdaptiveChatShell.wideBreakpoint - 1, 900),
      );

      expect(find.byType(VerticalDivider), findsNothing);
    });
  });

  // REQ-THEME-006: "confirm room sidebar can be resized" — the divider
  // between the sidebar and the chat is itself a drag handle.
  // covers: REQ-THEME-006
  group('AdaptiveChatShell sidebar resizing (REQ-THEME-006)', () {
    testWidgets(
      'defaults to the persisted/default sidebarWidth setting (340px)',
      (tester) async {
        await pump(tester, enabled: true, size: const Size(1400, 900));
        expect(
          tester.getSize(find.byKey(const Key('sidebar-content'))).width,
          340,
        );
      },
    );

    testWidgets('dragging the divider right widens the sidebar live, and the '
        'chosen width persists to AppState.sidebarWidth once the drag ends', (
      tester,
    ) async {
      await pump(tester, enabled: true, size: const Size(1400, 900));
      expect(
        tester.getSize(find.byKey(const Key('sidebar-content'))).width,
        340,
      );

      await tester.drag(
        find.byKey(const Key('sidebar-resize-handle')),
        const Offset(80, 0),
      );
      await tester.pump();

      expect(
        tester.getSize(find.byKey(const Key('sidebar-content'))).width,
        420,
      );
      // Persisted (not just a live drag value that would snap back if the
      // widget got rebuilt from scratch) — verified via the real
      // AppState().doubleOf, the same getter AdaptiveChatShell itself reads.
      expect(AppState().doubleOf(SettingKeys.sidebarWidth), 420);
    });

    testWidgets('dragging left narrows the sidebar', (tester) async {
      await pump(tester, enabled: true, size: const Size(1400, 900));

      await tester.drag(
        find.byKey(const Key('sidebar-resize-handle')),
        const Offset(-60, 0),
      );
      await tester.pump();

      expect(
        tester.getSize(find.byKey(const Key('sidebar-content'))).width,
        280,
      );
      expect(AppState().doubleOf(SettingKeys.sidebarWidth), 280);
    });

    testWidgets('cannot be dragged narrower than minSidebarWidth', (
      tester,
    ) async {
      await pump(tester, enabled: true, size: const Size(1400, 900));

      await tester.drag(
        find.byKey(const Key('sidebar-resize-handle')),
        const Offset(-500, 0),
      );
      await tester.pump();

      expect(
        tester.getSize(find.byKey(const Key('sidebar-content'))).width,
        AdaptiveChatShell.minSidebarWidth,
      );
    });

    testWidgets('cannot be dragged wider than maxSidebarWidth', (tester) async {
      await pump(tester, enabled: true, size: const Size(1400, 900));

      await tester.drag(
        find.byKey(const Key('sidebar-resize-handle')),
        const Offset(500, 0),
      );
      await tester.pump();

      expect(
        tester.getSize(find.byKey(const Key('sidebar-content'))).width,
        AdaptiveChatShell.maxSidebarWidth,
      );
    });

    testWidgets('cannot be dragged so wide the chat pane loses its minimum '
        'usable width, even when that is a tighter cap than maxSidebarWidth', (
      tester,
    ) async {
      // At 860px total: 860 - 320 (chat minimum) - 8 (divider) = 532, which
      // is LESS than maxSidebarWidth (560) — so on this window size, the
      // chat-minimum is the binding constraint, not maxSidebarWidth. Still
      // comfortably past wideBreakpoint (840), so the sidebar shows at all.
      await pump(tester, enabled: true, size: const Size(860, 900));

      await tester.drag(
        find.byKey(const Key('sidebar-resize-handle')),
        const Offset(10000, 0),
      );
      await tester.pump();

      expect(
        tester.getSize(find.byKey(const Key('sidebar-content'))).width,
        532,
      );
      expect(tester.getSize(find.byKey(const Key('chat-content'))).width, 320);
    });

    testWidgets('a fresh AdaptiveChatShell reflects a previously-persisted '
        'sidebarWidth on the very first frame (survives "restart")', (
      tester,
    ) async {
      await AppState().setDouble(SettingKeys.sidebarWidth, 500);
      await pump(tester, enabled: true, size: const Size(1400, 900));

      expect(
        tester.getSize(find.byKey(const Key('sidebar-content'))).width,
        500,
      );
    });
  });

  // REQ-PLAT-039: real fold/hinge posture, not just the width proxy above —
  // this sandbox has no foldable hardware/emulator, so these tests drive the
  // exact same FoldSignal shape MainActivity.kt's real "im.barechat/
  // fold_state" channel emits via FoldState.injectForTest, the same seam
  // test/barechat/fold_state_test.dart itself uses.
  // covers: REQ-PLAT-039
  group('AdaptiveChatShell live fold-state override (REQ-PLAT-039)', () {
    testWidgets('a live book-posture signal (half-opened + vertical hinge) '
        'shows the split even with the roomListSidebar setting off, once '
        'width clears the lower fold-override floor', (tester) async {
      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
      });
      // 700px: below wideBreakpoint (840) but above foldOverrideMinWidth
      // (588) — exactly the "DPI/scale keeps it under the ordinary
      // breakpoint" scenario this override exists for.
      await pump(tester, enabled: false, size: const Size(700, 900));

      expect(find.byKey(const Key('sidebar-content')), findsOneWidget);
      expect(find.byType(VerticalDivider), findsOneWidget);
    });

    testWidgets('the same live signal does NOT show the split below the '
        'absolute fold-override floor width', (tester) async {
      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
      });
      await pump(tester, enabled: false, size: const Size(500, 900));

      expect(find.byKey(const Key('chat-content')), findsOneWidget);
      expect(find.byKey(const Key('sidebar-content')), findsNothing);
    });

    testWidgets('half-opened with a HORIZONTAL hinge (tabletop posture) is '
        'NOT treated as the override signal — only a vertical hinge splits '
        'the display left/right', (tester) async {
      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'horizontal',
      });
      await pump(tester, enabled: false, size: const Size(700, 900));

      expect(find.byKey(const Key('chat-content')), findsOneWidget);
      expect(find.byKey(const Key('sidebar-content')), findsNothing);
    });

    testWidgets('a FLAT (fully unfolded, not held at an angle) signal with a '
        'vertical hinge IS treated as the override signal — the more common '
        'way people actually use an unfolded book-style foldable', (
      tester,
    ) async {
      FoldState.injectForTest({'state': 'flat', 'orientation': 'vertical'});
      await pump(tester, enabled: false, size: const Size(700, 900));

      expect(find.byKey(const Key('sidebar-content')), findsOneWidget);
    });

    testWidgets('a flat signal with a HORIZONTAL hinge (unfolded like a '
        'laptop keyboard) is NOT treated as the override signal', (
      tester,
    ) async {
      FoldState.injectForTest({'state': 'flat', 'orientation': 'horizontal'});
      await pump(tester, enabled: false, size: const Size(700, 900));

      expect(find.byKey(const Key('sidebar-content')), findsNothing);
    });

    testWidgets('no FoldingFeature at all (e.g. a plain tablet/desktop '
        'window) is NOT treated as the override signal', (tester) async {
      FoldState.injectForTest({'state': 'none', 'orientation': 'none'});
      await pump(tester, enabled: false, size: const Size(700, 900));

      expect(find.byKey(const Key('sidebar-content')), findsNothing);
    });

    testWidgets('a live fold signal arriving mid-session (not just at mount) '
        'triggers the split without needing to remount', (tester) async {
      await pump(tester, enabled: false, size: const Size(700, 900));
      expect(find.byKey(const Key('sidebar-content')), findsNothing);

      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
      });
      // Two pumps, not one: `TestWidgetsFlutterBinding.pump()` only actually
      // draws a frame when one is already scheduled at entry
      // (`hasScheduledFrame`) — otherwise it just flushes microtasks (see
      // its implementation). The stream event's delivery (and the
      // `setState` it triggers) is itself sitting in the microtask queue
      // right now, not yet run, so the FIRST pump flushes it (scheduling a
      // frame) without drawing it; the SECOND pump is the one that actually
      // renders that now-scheduled frame.
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('sidebar-content')), findsOneWidget);
    });

    testWidgets('the split disappears again once the live signal stops being '
        'a book posture (folding back closed), without touching the '
        'persisted setting', (tester) async {
      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
      });
      await pump(tester, enabled: false, size: const Size(700, 900));
      expect(find.byKey(const Key('sidebar-content')), findsOneWidget);

      FoldState.injectForTest({'state': 'flat', 'orientation': 'none'});
      // See the previous test's comment: a stream-delivered update needs
      // two pumps (flush the microtask that runs setState, then draw the
      // frame it scheduled), unlike a tap's onPressed, which runs setState
      // synchronously within the tap itself.
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('sidebar-content')), findsNothing);
      expect(AppState().boolOf(SettingKeys.roomListSidebar), isFalse);
    });

    testWidgets('a merely wide screen with no fold data at all (a tablet or '
        'desktop window) is unaffected — still gated on the setting exactly '
        'as before', (tester) async {
      await pump(tester, enabled: false, size: const Size(1400, 900));
      expect(find.byKey(const Key('sidebar-content')), findsNothing);
    });
  });

  // REQ-PLAT-039 (verify clause: "the conversation list can be collapsed"):
  // previously satisfied only by leaving the split view to flip the
  // Settings-page toggle — this in-context button collapses it immediately.
  // covers: REQ-PLAT-039
  group('AdaptiveChatShell in-context collapse affordance (REQ-PLAT-039)', () {
    testWidgets('tapping it turns off the persisted setting when that is '
        'what is showing the split (the ordinary, non-foldable case)', (
      tester,
    ) async {
      await pump(tester, enabled: true, size: const Size(1400, 900));
      expect(find.byKey(const Key('sidebar-content')), findsOneWidget);

      await tester.tap(find.byKey(const Key('sidebar-collapse-button')));
      await tester.pump();

      expect(find.byKey(const Key('sidebar-content')), findsNothing);
      expect(AppState().boolOf(SettingKeys.roomListSidebar), isFalse);
    });

    testWidgets('tapping it hides a fold-triggered split for the rest of '
        'this book posture, without needing to flip the (already-off) '
        'persisted setting', (tester) async {
      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
      });
      await pump(tester, enabled: false, size: const Size(700, 900));
      expect(find.byKey(const Key('sidebar-content')), findsOneWidget);

      await tester.tap(find.byKey(const Key('sidebar-collapse-button')));
      await tester.pump();

      expect(find.byKey(const Key('sidebar-content')), findsNothing);
      expect(
        AppState().boolOf(SettingKeys.roomListSidebar),
        isFalse,
        reason:
            'was already off — collapsing a fold-only split must not need to flip it',
      );

      // Still reporting the same live book posture, so without the
      // dismissal the split would otherwise still be showing.
      await tester.pump();
      expect(find.byKey(const Key('sidebar-content')), findsNothing);
    });

    testWidgets('a fresh unfold after folding back closed shows the split '
        'again, even after a previous collapse-button dismissal', (
      tester,
    ) async {
      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
      });
      await pump(tester, enabled: false, size: const Size(700, 900));
      await tester.tap(find.byKey(const Key('sidebar-collapse-button')));
      await tester.pump();
      expect(find.byKey(const Key('sidebar-content')), findsNothing);

      // Each stream-delivered update needs two pumps — see the "live
      // fold-state override" group's own comment on this same mechanism.
      FoldState.injectForTest({'state': 'flat', 'orientation': 'none'});
      await tester.pump();
      await tester.pump();
      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
      });
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('sidebar-content')), findsOneWidget);
    });

    testWidgets('meets the 48x48 minimum touch target size', (tester) async {
      await pump(tester, enabled: true, size: const Size(1400, 900));

      final size = tester.getSize(
        find.byKey(const Key('sidebar-collapse-button')),
      );
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    });
  });
}
