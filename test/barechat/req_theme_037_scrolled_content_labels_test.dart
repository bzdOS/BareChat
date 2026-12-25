// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-037 (split out of REQ-THEME-036, 2026-09-09): REQ-THEME-036's own
// 2026-08-27 measurement flagged every capture PARTIAL — a node still
// offering scrollUp/scrollDown means content below the fold was never built
// and therefore never examined, since Flutter's ListView.builder/SliverList
// only construct children near the current scroll position. The 25 controls
// REQ-THEME-036 fixed were a lower bound on that one viewport, not a ceiling
// on the app.
//
// chat_view.dart's message timeline (lib/barechat/ui/chat_view.dart's
// `ListView.builder(controller: _scrollController, reverse: true, ...)`) is
// the "candidate screen" this requirement's own verify text names — the one
// genuinely lazy, below-the-fold-hiding scrollable among the screens
// REQ-THEME-036 touched (its room-header icons live in a fixed AppBar, and
// its composer buttons are laid out in a plain, eagerly-built Row — neither
// hides anything behind lazy construction the way a long message history
// does). No on-device uiautomator pass is possible this pass (code-only, no
// VM access — see this entry's own audit "DEVICE-TODO" gap), so this
// suite reproduces chat_view.dart's exact `ListView.builder(reverse: true)`
// shape with BCMessageBubble (the actual per-message widget, already the
// subject of REQ-THEME-019's exhaustive Semantics(button,label) sweep) and
// literally walks the built SemanticsNode tree after scrolling PAST the
// initial viewport, replicating scripts/check_ui_snapshot.py's own
// tooltipOnly/unlabeledActionable classification (an actionable node with no
// label — tooltip present makes it tooltipOnly, tooltip absent makes it
// unlabeledActionable; textField and hidden nodes are excluded exactly as
// that script excludes them).
//
// Per this project's own REQ-PLAT-056 precedent, this is real, falsified
// evidence at the Flutter-semantics level, not a substitute for the actual
// device/uiautomator confirmation the requirement's own verify text asks
// for — that stays a device-todo.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Replicates scripts/check_ui_snapshot.py's own two classifications (see
/// check_screen()'s "unlabeled actionable" / "tooltip-only" blocks) against a
/// real, live SemanticsNode tree instead of a static XML dump. Returns one
/// human-readable description per violation found, empty when clean.
List<String> sweepForUnnamedActionableNodes(SemanticsNode root) {
  final problems = <String>[];
  void visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    final hasTapOrLongPress =
        data.hasAction(SemanticsAction.tap) ||
        data.hasAction(SemanticsAction.longPress);
    final isHidden = data.hasSemanticsFlag(SemanticsFlag.isHidden);
    final isTextField = data.hasSemanticsFlag(SemanticsFlag.isTextField);
    if (hasTapOrLongPress && !isHidden) {
      if (data.label.isEmpty && !isTextField) {
        if (data.tooltip.isNotEmpty) {
          problems.add(
            'node ${node.id} is named ONLY by tooltip (${data.tooltip!}) '
            '(rect ${node.rect}) — a tap/longPress target with an empty label.',
          );
        } else {
          problems.add(
            'node ${node.id} is actionable with NO label and NO tooltip '
            '(rect ${node.rect}) — invisible to a screen reader and unaddressable by label.',
          );
        }
      }
    }
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root);
  return problems;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  group('sanity check: the sweep function really does catch both broken '
      'shapes, and stays quiet on clean ones (falsified in the "still '
      'broken" direction first)', () {
    testWidgets('catches a tooltip-only node and an unlabeled-actionable node '
        'mixed among ordinary content', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const Text('ordinary non-interactive text'),
                Semantics(
                  button: true,
                  label: 'Properly labeled button',
                  child: Material(
                    child: InkWell(
                      onTap: () {},
                      child: const SizedBox(width: 48, height: 48),
                    ),
                  ),
                ),
                IconButton(
                  icon: const BCIcon(BCIcons.refresh),
                  tooltip: 'Refresh (Ctrl+R)',
                  onPressed: () {},
                ),
                GestureDetector(
                  onTap: () {},
                  child: const SizedBox(
                    width: 48,
                    height: 48,
                    child: BCIcon(BCIcons.x),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final problems = sweepForUnnamedActionableNodes(
        rootSemanticsNodeOf(tester),
      );
      expect(
        problems.length,
        2,
        reason:
            'expected exactly the tooltip-only IconButton and the '
            'unlabeled GestureDetector to be flagged, nothing else: $problems',
      );
      expect(
        problems.any(
          (p) =>
              p.contains('ONLY by tooltip') && p.contains('Refresh (Ctrl+R)'),
        ),
        isTrue,
      );
      expect(
        problems.any((p) => p.contains('NO label and NO tooltip')),
        isTrue,
      );
    });

    testWidgets('a screen with only properly labeled controls sweeps clean', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Semantics(
              button: true,
              label: 'Send',
              child: Material(
                child: InkWell(
                  onTap: () {},
                  child: const SizedBox(width: 48, height: 48),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final problems = sweepForUnnamedActionableNodes(
        rootSemanticsNodeOf(tester),
      );
      expect(problems, isEmpty);
    });
  });

  group('REQ-THEME-037: chat_view.dart\'s message timeline, scrolled well '
      'past the initial viewport', () {
    BCEvent textEvent(int i) => BCEvent(
      'ev$i',
      senderId: i.isEven ? '@alice:example.org' : '@bob:example.org',
      senderName: i.isEven ? 'Alice' : 'Bob',
      body: 'message number $i — distinguishing marker MARKER_$i',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch - i * 60000,
    );

    /// A representative mix of message shapes REQ-THEME-019 already swept
    /// (image/sticker/link-preview/reaction/reply/outgoing/pinned), repeated
    /// across a long enough history that most instances sit below the fold
    /// of any ordinary phone-sized viewport.
    Widget bubbleForIndex(int i) {
      final e = textEvent(i);
      switch (i % 7) {
        case 0:
          return BCMessageBubble(
            key: ValueKey('bubble$i'),
            event: e,
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            isImage: true,
            imageUrl: 'mxc://example.org/photo$i',
            onReact: (_) {},
            onDelete: () {},
          );
        case 1:
          return BCMessageBubble(
            key: ValueKey('bubble$i'),
            event: BCEvent(
              e.id,
              senderId: e.senderId,
              senderName: e.senderName,
              body: e.body,
              messageType: 'm.sticker',
              eventType: 'm.room.message',
              content: {'url': 'mxc://example.org/sticker$i'},
              originServerTs: e.originServerTs,
            ),
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            isImage: true,
            onReact: (_) {},
            onDelete: () {},
          );
        case 2:
          return BCMessageBubble(
            key: ValueKey('bubble$i'),
            event: e,
            roomId: '!room:example.org',
            outgoing: false,
            reactions: [
              BCEvent(
                'r$i',
                senderId: '@bob:example.org',
                eventType: 'm.reaction',
                content: {
                  'm.relates_to': {
                    'rel_type': 'm.annotation',
                    'event_id': e.id,
                    'key': '👍',
                  },
                },
              ),
            ],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: () {},
          );
        case 3:
          return BCMessageBubble(
            key: ValueKey('bubble$i'),
            event: e,
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            ogDataList: [
              OGData(
                url: 'https://a.example.org/$i',
                title: 'Preview title $i',
              ),
            ],
            onReact: (_) {},
            onDelete: () {},
          );
        case 4:
          return BCMessageBubble(
            key: ValueKey('bubble$i'),
            event: e,
            roomId: '!room:example.org',
            outgoing: true,
            reactions: const [],
            resolveMxc: (s) => s,
            isPinned: true,
            onReact: (_) {},
            onDelete: () {},
          );
        case 5:
          return BCMessageBubble(
            key: ValueKey('bubble$i'),
            event: e,
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            encrypted: true,
            onReact: (_) {},
            onDelete: () {},
            onReply: () {},
            onOpenThread: () {},
            threadReplyCount: 2,
          );
        default:
          return BCMessageBubble(
            key: ValueKey('bubble$i'),
            event: e,
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: () {},
          );
      }
    }

    const itemCount = 60;

    Future<ScrollController> pumpTimeline(WidgetTester tester) async {
      // previewLines is set EXPLICITLY to 2 here, not left at its default
      // (8): this sweep needs the timeline long enough that a single jump to
      // maxScrollExtent reaches the far end, which was tuned against the
      // short collapsed bubbles of the old default. The default itself is
      // covered by message_preview_lines_default_test.dart.
      await AppState().setDouble(SettingKeys.previewLines, 2);
      addTearDown(() => AppState().setDouble(SettingKeys.previewLines, 8));
      final controller = ScrollController();
      tester.view.physicalSize = const Size(600, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView.builder(
              controller: controller,
              reverse: true,
              itemCount: itemCount,
              itemBuilder: (context, i) => bubbleForIndex(i),
            ),
          ),
        ),
      );
      await tester.pump();
      return controller;
    }

    // a lazy list only estimates its end from what it has built
    Future<void> jumpToEnd(WidgetTester tester, ScrollController c) async {
      do {
        c.jumpTo(c.position.maxScrollExtent);
        await tester.pumpAndSettle();
      } while (c.position.pixels < c.position.maxScrollExtent);
    }

    testWidgets('proves the sweep reaches genuinely below-fold content: a '
        'high-index message is absent before scrolling and present after', (
      tester,
    ) async {
      final controller = await pumpTimeline(tester);

      expect(
        find.textContaining('MARKER_59'),
        findsNothing,
        reason:
            'a 700px viewport of ~60-90px bubbles must not have built index 55 yet — '
            'if it did, this test would not actually be checking below-the-fold content',
      );

      await jumpToEnd(tester, controller);

      expect(
        find.textContaining('MARKER_59'),
        findsWidgets,
        reason:
            'scrolling to the end must have built the far end of the list — '
            'this is the below-fold content REQ-THEME-036\'s capture never examined',
      );
    });

    testWidgets('no tooltipOnly or unlabeledActionable node exists in the '
        'below-fold portion of the timeline, across every message shape '
        'REQ-THEME-019 already swept (image/sticker/reaction/link/pinned/'
        'outgoing/thread-reply/encrypted)', (tester) async {
      final controller = await pumpTimeline(tester);
      await jumpToEnd(tester, controller);

      // Confirm real below-fold content was actually built before drawing
      // any conclusion from a clean sweep -- an empty result from content
      // that was never built would be the exact "instrument silent because
      // it never reached the defect" trap this project's evidence rules warn
      // about, not a real finding.
      expect(find.textContaining('MARKER_59'), findsWidgets);
      expect(
        find.byKey(ValueKey('bubble${itemCount - 1}')),
        findsOneWidget,
        reason:
            'the far (highest-index, reverse:true) end of the list must be built',
      );

      // Bubbles are taller than the 60-90px this test was written around, so
      // the far end of the list is only a handful of messages. Sweep at every
      // scroll position past the first viewport instead, so every message
      // shape in the history is examined, not just the last few.
      final problems = <String>{
        ...sweepForUnnamedActionableNodes(rootSemanticsNodeOf(tester)),
      };
      final maxExtent = controller.position.maxScrollExtent;
      for (var offset = 700.0; offset < maxExtent; offset += 350) {
        controller.jumpTo(offset);
        await tester.pumpAndSettle();
        problems.addAll(
          sweepForUnnamedActionableNodes(rootSemanticsNodeOf(tester)),
        );
      }
      expect(
        problems,
        isEmpty,
        reason:
            'every actionable control below the fold must carry its own label, '
            'matching what REQ-THEME-036 already fixed for the first viewport: $problems',
      );
    });
  });
}
