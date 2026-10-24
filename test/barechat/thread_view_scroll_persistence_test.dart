// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget test for BCThreadView's scroll-position persistence (REQ-CHAT-058):
// the requirement's verify step is "navigate away and back; verify scroll
// position in the thread is restored" — the pre-existing in-memory-only
// cache satisfied that within a single app session, but a genuine app
// restart (a fresh process, so the in-memory map starts out empty) lost
// the position entirely. This locks down the SharedPreferences-backed
// persistence added to close that gap.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/thread_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    // Ephemeral (no dbPath) init — enough for BareChatBackend().userId
    // calls to be safe, mirroring message_bubble_test.dart's setup.
    await BareChatBackend().init();
  });

  BCEvent event(String id, {String? relatesToRoot, int ts = 0}) => BCEvent(
    id,
    senderId: '@alice:example.org',
    senderName: 'Alice',
    body: 'reply $id',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: ts,
    content: relatesToRoot == null
        ? null
        : {
            'body': 'reply $id',
            'msgtype': 'm.text',
            'm.relates_to': {'rel_type': 'm.thread', 'event_id': relatesToRoot},
          },
  );

  /// A ChatController with enough loaded thread replies (root + 40 fake
  /// replies, all real m.thread-related events per [event] above) to give
  /// the thread's ListView a genuine scrollable extent.
  ChatController controllerWithLongThread(String rootId) {
    final ctrl = ChatController('!room:example.org', BareChatBackend());
    ctrl.events = [
      for (var i = 40; i >= 1; i--)
        event('reply-$i', relatesToRoot: rootId, ts: i),
      event(rootId, ts: 0),
    ];
    return ctrl;
  }

  Widget threadViewOf(ChatController ctrl, BCEvent root) => MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: Scaffold(
      body: BCThreadView(
        roomId: '!room:example.org',
        rootEvent: root,
        controller: ctrl,
        resolveMxc: (s) => s,
        currentUserId: '@alice:example.org',
      ),
    ),
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // NOTE on why this is two separate tests rather than one "scroll, leave,
  // reopen" test: `_BCThreadViewState._scrollOffsets` (thread_view.dart) is
  // a *static*, module-level in-memory map that is never cleared, including
  // between the two phases of a single test body — it lives for the whole
  // Dart isolate the test file runs in. A single "scroll then reopen the
  // same rootId" test would therefore pass even if the SharedPreferences
  // code were entirely broken, because `initState`'s `inMemory` lookup
  // would already be non-null from phase one's live `_onScroll` writes,
  // which also means `_restorePersistedOffset` (the code actually under
  // test) would never even run. Testing the write half and the read half
  // independently, each with a rootId untouched by the other, is the only
  // way to prove the SharedPreferences path itself works.

  testWidgets(
    'scrolling then disposing persists the offset to SharedPreferences',
    (tester) async {
      const rootId = 'persist-write';
      final root = event(rootId);
      final ctrl = controllerWithLongThread(rootId);

      await tester.pumpWidget(threadViewOf(ctrl, root));
      await tester.pumpAndSettle();

      final scrollable = find.byType(Scrollable).first;
      await tester.drag(scrollable, const Offset(0, -600));
      await tester.pumpAndSettle();

      final scrolledTo = tester
          .state<ScrollableState>(scrollable)
          .position
          .pixels;
      expect(scrolledTo, greaterThan(0));

      // Dispose this instance (simulates navigating away) so
      // BCThreadView.dispose()'s persistence write fires.
      await tester.pumpWidget(const SizedBox());
      ctrl.dispose();
      // The SharedPreferences write in dispose() is a fire-and-forget Future
      // (the widget is already mid-teardown, nothing to await there) — give
      // the microtask queue a couple of turns so it actually lands before we
      // read it back below.
      await tester.pump();
      await tester.pump();

      final prefs = await SharedPreferences.getInstance();
      // Mirrors the private `_persistedOffsetKey` format in thread_view.dart.
      final persisted = prefs.getDouble('thread_scroll_offset_$rootId');
      expect(persisted, isNotNull);
      expect(persisted, closeTo(scrolledTo, 0.5));
    },
  );

  testWidgets(
    'a fresh mount with no in-memory state restores a persisted offset from disk',
    (tester) async {
      // A rootId that has never appeared in this test file/isolate before —
      // `_scrollOffsets['persist-read']` is guaranteed to still be null in
      // memory, so `initState` must actually go through
      // `_restorePersistedOffset()`'s SharedPreferences read to end up
      // anywhere but 0.
      const rootId = 'persist-read';
      const seededOffset = 37.0;
      SharedPreferences.setMockInitialValues({
        'thread_scroll_offset_$rootId': seededOffset,
      });

      final root = event(rootId);
      final ctrl = controllerWithLongThread(rootId);
      await tester.pumpWidget(threadViewOf(ctrl, root));
      // The restore is async (SharedPreferences read) and jumps on a
      // post-frame callback once the list has laid out — pumpAndSettle
      // drains both.
      await tester.pumpAndSettle();

      final restoredTo = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .pixels;
      expect(restoredTo, closeTo(seededOffset, 0.5));

      ctrl.dispose();
    },
  );

  testWidgets(
    'a thread opened for the first time starts at the top (no crash, no bogus jump)',
    (tester) async {
      const rootId = 'root-2';
      final root = event(rootId);
      final ctrl = controllerWithLongThread(rootId);

      await tester.pumpWidget(threadViewOf(ctrl, root));
      await tester.pumpAndSettle();

      final pixels = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .pixels;
      expect(pixels, 0);

      ctrl.dispose();
    },
  );

  testWidgets(
    'REQ-PLAT-025: the thread composer\'s Send button has a VoiceOver-readable '
    'Tooltip, matching the main chat composer\'s own Send button',
    (tester) async {
      const rootId = 'root-tooltip';
      final root = event(rootId);
      final ctrl = controllerWithLongThread(rootId);

      await tester.pumpWidget(threadViewOf(ctrl, root));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Send'), findsOneWidget);

      ctrl.dispose();
    },
  );
}
