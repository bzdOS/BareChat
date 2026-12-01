// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-THEME-037: the ten findings a device pass reported -- controls named
// only by a tooltip, and tap targets below Material's 48x48 minimum.
//
// This file reuses the CHECKER'S OWN RULES rather than restating them, so the
// thing measured here is the same thing scripts/check_ui_snapshot.py reports:
//   * UNLABELED ACTIONABLE -- a node with a tap action and no label,
//   * NAMED ONLY BY TOOLTIP -- announced, but unreachable by any label search,
//   * TAP TARGET TOO SMALL -- tappable and under 48x48.
//
// The screens are the real widgets: BCChatList for the room list (the same
// harness the REQ-PLAT-058 suite uses) and BCMessageBubble for the timeline,
// at a phone size and at a desktop one, because every finding below was
// measured at one of the two.
//
// WHAT IT DOES NOT DO: this is Flutter's framework tree, so it says nothing
// about what a platform bridge then does with it -- the same limit the
// REQ-PLAT-058 suite states, and the reason the ledger and the device pass
// stay the authority on the platform half. What it does give is a number for
// every control this requirement named, measured before and after.

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const minTap = 48.0;

/// The filter chips this screen is known to carry, as their first line. A chip
/// labelled "Muted (3)" reports both the count and the name, so the name is
/// what identifies the control. Kept explicit rather than pattern-matched so
/// that a chip which STOPS being rendered fails the check instead of quietly
/// dropping out of it.
const chipLabels = <String>{
  'All',
  'Unread',
  'Invites',
  'Spaces',
  'Direct',
  'Groups',
  'Mentions',
  'Muted',
  'Fav',
  'Archived',
  'Hide empty',
  'Manual order',
};

class Finding {
  Finding(this.rule, this.label, this.tooltip, this.w, this.h, this.actions);
  final String rule;
  final String label;
  final String tooltip;
  final double w;
  final double h;
  final List<String> actions;
  @override
  String toString() =>
      '$rule: label=${label.isEmpty ? "<none>" : label} '
      'tooltip=${tooltip.isEmpty ? "<none>" : tooltip} ${w}x$h ${actions.join(",")}';
}

/// REQ-PLAT-058, second half: a control that is NAMED but has no action is
/// worse than one with no name at all -- a screen reader announces it and then
/// activation does nothing, and every check that only looks for missing names
/// passes it. This was measured on a running desktop build: nine controls in a
/// chat's app bar reported actions=-, all of them named, all of them inert.
///
/// It belongs next to the other three rules because it is the same kind of
/// thing: a mechanical property of the node, checkable without a device, and
/// the kind that silently comes back.
List<Finding> scanInert(SemanticsNode node) {
  final out = <Finding>[];
  final d = node.getSemanticsData();
  final named = d.label.isNotEmpty || (d.tooltip?.isNotEmpty ?? false);
  final actionable =
      d.hasAction(SemanticsAction.tap) ||
      d.hasAction(SemanticsAction.longPress) ||
      d.hasFlag(SemanticsFlag.isButton) ||
      d.hasFlag(SemanticsFlag.isTextField);
  if (named && actionable && !d.hasAction(SemanticsAction.tap)) {
    out.add(
      Finding(
        'NAMED BUT INERT',
        d.label,
        d.tooltip ?? '',
        node.rect.width,
        node.rect.height,
        const ['<none>'],
      ),
    );
  }
  node.visitChildren((child) {
    out.addAll(scanInert(child));
    return true;
  });
  return out;
}

/// The checker's three rules, applied to the framework tree.
List<Finding> scan(SemanticsNode node) {
  final out = <Finding>[];
  final d = node.getSemanticsData();
  final acts = <String>[];
  for (final a in SemanticsAction.values) {
    if (d.hasAction(a)) acts.add(a.name);
  }
  final tappable =
      d.hasAction(SemanticsAction.tap) ||
      d.hasAction(SemanticsAction.longPress);
  final label = d.label;
  final tooltip = d.tooltip ?? '';
  if (tappable && label.isEmpty) {
    out.add(
      Finding(
        'UNLABELED ACTIONABLE',
        label,
        tooltip,
        node.rect.width,
        node.rect.height,
        acts,
      ),
    );
  }
  if (tappable && label.isEmpty && tooltip.isNotEmpty) {
    out.add(
      Finding(
        'NAMED ONLY BY TOOLTIP',
        label,
        tooltip,
        node.rect.width,
        node.rect.height,
        acts,
      ),
    );
  }
  if (tappable && (node.rect.width < minTap || node.rect.height < minTap)) {
    out.add(
      Finding(
        'TAP TARGET TOO SMALL',
        label,
        tooltip,
        node.rect.width,
        node.rect.height,
        acts,
      ),
    );
  }
  node.visitChildren((child) {
    out.addAll(scan(child));
    return true;
  });
  return out;
}

List<SemanticsNode> allNodes(SemanticsNode node) {
  final out = <SemanticsNode>[node];
  node.visitChildren((child) {
    out.addAll(allNodes(child));
    return true;
  });
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await BareChatBackend().init();
    // Widget tests run their own main(), so the app's
    // initializeDateFormatting() never happens here; without it any locale
    // past the compiled-in default throws (same reason the bubble suite
    // calls it).
    await initializeDateFormatting();
  });

  Widget chatList() {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => BCChatList(
            rooms: [
              BCRoom('!a:s.org', name: 'Alpha Room'),
              BCRoom('!b:s.org', name: 'Beta Room'),
            ],
            isLoggedIn: true,
          ),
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
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  BCEvent outgoingTextEvent() => BCEvent(
    '\$evt1:example.org',
    senderId: '@me:example.org',
    senderName: 'Me',
    body: 'a message of my own',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: 1750000000000,
  );

  Widget bubble({required BCEvent event}) => MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: Scaffold(
      body: BCMessageBubble(
        event: event,
        roomId: '!room:example.org',
        outgoing: true,
        canRedactOthers: false,
        reactions: const [],
        resolveMxc: (s) => s,
        onReact: (_) {},
        onDelete: () {},
      ),
    ),
  );

  group('REQ-THEME-037: the room list', () {
    testWidgets('the room-options button is findable by its own label, and '
        'keeps its tap action', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(chatList());
        await tester.pumpAndSettle();

        final button = find.bySemanticsLabel('More');
        expect(
          button,
          findsOneWidget,
          reason:
              'the button must be reachable by label, not by tooltip '
              'alone',
        );
        final node = tester.getSemantics(button);
        final data = node.getSemanticsData();
        expect(
          data.hasAction(SemanticsAction.tap),
          isTrue,
          reason:
              'a node with a name but no tap is worse than an unnamed '
              'one: it announces a control that does nothing',
        );
      } finally {
        handle.dispose();
      }
    });

    for (final size in const [Size(1280, 800), Size(400, 900)]) {
      testWidgets('at ${size.width.toInt()}x${size.height.toInt()}: what is '
          'still open on this screen is measured, and the two 72x72 controls '
          'are at least big enough to hit', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(chatList());
          await tester.pumpAndSettle();

          final root =
              tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
          final findings = scan(root);

          // The chips used to be the room list's one remaining sizing family
          // at 40 tall; they are now raised to 48, so they no
          // longer appear in the open-findings scan. Pin the improvement
          // instead of the old open state.
          final chips = findings
              .where(
                (f) => f.rule == 'TAP TARGET TOO SMALL' && f.label.isNotEmpty,
              )
              .toList();
          expect(
            chips,
            isEmpty,
            reason:
                'the chips should have cleared 48 after the fix; if any '
                'are still under 48, that is a regression',
          );
          // The room list's own findings are measured and printed, not
          // asserted: the chips' 40px tap target and the tooltip-only room
          // rows are all still open, and asserting them here would assert
          // something untrue. What this commit fixes is asserted below.
          // ignore: avoid_print
          print(
            'REQ-THEME-037 open findings at ${size.width.toInt()}x'
            '${size.height.toInt()}:\n${findings.join("\n")}',
          );

          expect(
            findings.where(
              (f) =>
                  f.rule == 'TAP TARGET TOO SMALL' && f.label.contains('Muted'),
            ),
            isEmpty,
            reason:
                'the chips should have cleared 48 after the fix; a Muted '
                'chip still under 48 is a regression',
          );

          // REQ-THEME-037 (the chip WIDTH, resolved).
          //
          // "Muted" was reported one pixel wide on a running desktop build, at
          // every window width. Two earlier passes read that as a defect of
          // that one chip's width; it is not. The chip's own layout was ~93px
          // and correct -- what came back one pixel wide is the SEMANTICS
          // RECT, because Flutter intersects every child's semantics rect with
          // the scroll viewport's rect extended by its cache extent
          // (describeSemanticsClip in rendering/viewport.dart, applied where
          // the clip rects are intersected in rendering/object.dart). The row
          // sits inside a maxWidth:800 column, so its viewport is 776px wide
          // at EVERY window size, which is why the same chip was always the
          // victim and why widening the window changed nothing. Which chip it
          // is depends only on where the edge falls: a chip that happens to
          // straddle it is the one that comes back narrowed, whatever its
          // label. It could equally have been "Fav".
          //
          // So the rule is the general one: a chip's REPORTED rect has to
          // match the space actually laid out for it. That is measurable here
          // without a device and without knowing any chip's width in advance:
          // the layout size comes from the FilterChip's own render object, the
          // reported rect from the semantics tree, and the two must agree.
          //
          // Deliberately NOT the old "no chip under 48px wide": that measured
          // a floor no chip was ever near, so it was true on main and blind to
          // a real defect. This one fails on main.
          final chipFinder = find.byType(FilterChip);
          expect(
            chipFinder,
            findsWidgets,
            reason:
                'the filter chips must be on screen for this file to '
                'mean anything: a check over nothing is what let a one pixel '
                'chip through twice',
          );

          final laidOut = <String, double>{};
          for (var i = 0; i < tester.widgetList(chipFinder).length; i++) {
            final chip = tester.widget<FilterChip>(chipFinder.at(i));
            final label = chip.label is Text ? (chip.label as Text).data : null;
            if (label == null) continue;
            laidOut[label.split('\n').first] = tester
                .getSize(chipFinder.at(i))
                .width;
          }

          // REQ-THEME-037, revisited deliberately rather than silently: the
          // chip row now wraps at EVERY window size, so the compact-window
          // trade this file used to pin is gone. That trade existed because a
          // wrapped row costs the empty state its room at 640x360
          // (REQ-ROOM-018). What it bought was a scrolling viewport, and a
          // viewport reports whichever chip straddles its edge clipped to the
          // visible sliver -- laid out at a real ~150px, reported at 0.8px, and
          // unreachable by coordinate and by semantics alike. A chip that is
          // visible but not addressable is worth more than the empty state, so
          // the row wraps, and both halves of that are asserted here at every
          // size this file measures instead of being assumed.
          final scrollsHere = <String>[];
          for (final chip in allNodes(root)) {
            final d = chip.getSemanticsData();
            if (!d.flagsCollection.isButton ||
                !d.hasAction(SemanticsAction.tap) ||
                !chipLabels.contains(d.label.split('\n').first)) {
              continue;
            }
            var ancestor = chip.parent;
            while (ancestor != null) {
              final ad = ancestor.getSemanticsData();
              if (ad.hasAction(SemanticsAction.scrollLeft) ||
                  ad.hasAction(SemanticsAction.scrollRight)) {
                scrollsHere.add(d.label.split('\n').first);
                break;
              }
              ancestor = ancestor.parent;
            }
          }
          // Asserted against the window this file set, not against whatever
          // _filterChips decided to do: a threshold inside the widget would let
          // the widget agree with itself. This asks the window.
          expect(
            scrollsHere,
            isEmpty,
            reason:
                'the filter row must not sit in a horizontal viewport at '
                'ANY window size: the viewport reports whichever chip '
                'straddles its edge clipped to the visible sliver, and that '
                'chip is then not addressable by coordinate. If the row '
                'scrolls here, the wrap has gone back to being conditional: '
                '$scrollsHere',
          );

          final misreported = <String>[];
          for (final chip in allNodes(root)) {
            final d = chip.getSemanticsData();
            if (!d.flagsCollection.isButton ||
                !d.hasAction(SemanticsAction.tap)) {
              continue;
            }
            final name = d.label.split('\n').first;
            final real = laidOut[name];
            if (real == null) continue;
            if ((chip.rect.width - real).abs() > 1.0) {
              misreported.add(
                '$name reports '
                '${chip.rect.width.toStringAsFixed(1)}px, laid out '
                '${real.toStringAsFixed(1)}px',
              );
            }
          }
          expect(
            misreported,
            isEmpty,
            reason:
                'a chip whose reported rect does not match its own '
                'layout has been clipped by the row, and is then no longer '
                'addressable by coordinate: $misreported',
          );

          // REQ-THEME-037 (naming half): the switch-account control must be
          // findable by its label and still activate. Before the fix its node
          // carried a tooltip and no label at all, which the checker reports
          // as NAMED ONLY BY TOOLTIP.
          final switchAccount = allNodes(root)
              .where(
                (n) => n.getSemanticsData().label.contains('Add or switch accounts'),
              )
              .toList();
          expect(
            switchAccount,
            hasLength(1),
            reason:
                'exactly one node, named by label -- not two, and not a '
                'named wrapper around an unnamed button:\n'
                '${findings.join("\n")}',
          );
          for (final n in switchAccount) {
            expect(
              n.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
              reason: 'naming a control must never cost it its action',
            );
            expect(n.rect.width, greaterThanOrEqualTo(minTap));
            expect(n.rect.height, greaterThanOrEqualTo(minTap));
          }
          // and it is gone from the checker's own findings
          expect(
            findings.where(
              (f) =>
                  f.tooltip.contains('Add or switch accounts') ||
                  f.label.contains('Add or switch accounts'),
            ),
            isEmpty,
            reason: 'the switch-account control must raise no finding at all',
          );

          // The room-options popup is the other one named by measurement. It
          // is still open: `PopupMenuButton` exposes no controller in this
          // Flutter version, so its tap action cannot be mirrored onto an
          // outer wrapper the way the switch-account button's could, and
          // `excludeSemantics` without an action would leave the control
          // NAMED but inert -- worse than tooltip-only. Pinned as open.
          final roomOptions = allNodes(root)
              .where(
                // Labelled "More" since 075ae954: this menu opens global
                // navigation/create actions, not room settings.
                (n) => (n.getSemanticsData().tooltip ?? '').contains('More'),
              )
              .toList();
          expect(roomOptions, isNotEmpty);
          for (final n in roomOptions) {
            expect(n.rect.width, greaterThanOrEqualTo(minTap));
            expect(n.rect.height, greaterThanOrEqualTo(minTap));
          }

          // REQ-PLAT-058, second half: a named control must also be OPERABLE.
          // This is the rule that would have caught the nine app-bar controls
          // measured inert on a running desktop build -- every one of them was
          // named, and none of them could be activated.
          final inert = scanInert(root);
          expect(
            inert,
            isEmpty,
            reason:
                'every named control must expose a tap action:\n'
                '${inert.join("\n")}',
          );
        } finally {
          handle.dispose();
        }
      });
    }
  });

  group('REQ-THEME-037: the timeline', () {
    testWidgets('the status line is at least 48x48 and nothing in the bubble '
        'is smaller', (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(bubble(event: outgoingTextEvent()));
        await tester.pumpAndSettle();

        final root =
            tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
        final small = scan(
          root,
        ).where((f) => f.rule == 'TAP TARGET TOO SMALL').toList();

        // The status line is the control this requirement named by
        // measurement; it must clear 48x48. (The footer's copy-message-ID /
        // copy-permalink icons were removed in B4 — those actions now live in
        // the long-press sheet's ListTiles, not in the timeline.)
        for (final want in ['Tap to view details']) {
          final nodes = allNodes(
            root,
          ).where((n) => n.getSemanticsData().hint.contains(want)).toList();
          expect(
            nodes,
            isNotEmpty,
            reason: 'expected a control labelled "$want" in the bubble',
          );
          for (final n in nodes) {
            expect(
              n.rect.width,
              greaterThanOrEqualTo(minTap),
              reason: '"$want" is ${n.rect.width} wide',
            );
            expect(
              n.rect.height,
              greaterThanOrEqualTo(minTap),
              reason: '"$want" is ${n.rect.height} tall',
            );
          }
        }

        // Nothing else in the bubble may have been made worse by it.
        expect(
          small,
          isEmpty,
          reason:
              'no tappable node in the bubble may be under 48x48:\n'
              '${small.join("\n")}',
        );
      } finally {
        handle.dispose();
      }
    });
  });

  group('REQ-THEME-037: the empty room list', () {
    Widget emptyList() {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) =>
                const BCChatList(rooms: [], isLoggedIn: true),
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
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      );
    }

    // REQ-THEME-037 (join-room button): a device capture reported this
    // control at 347.4x6.5. Measured here, the control itself lays out at a
    // full 48px-tall tap target with its own label -- the 6.5px is the
    // semantics rect clipped by the capture's scroll viewport (the fixed
    // 0.6-height empty-state box starts below the wrapped filter-chip rows,
    // so on a short viewport the box bottom sits past the visible edge),
    // not a property of the button. Resizing the 0.6 box would rewrite
    // REQ-ROOM-018's pinned layout, so this pins the intrinsic target
    // instead, and the honest re-capture (with a room, or scrolled) covers
    // the rest.
    for (final entry in const [
      (Size(1280, 800), 1.5),
      (Size(1280, 800), 1.0),
    ]) {
      testWidgets(
        'the join-room button is at least 48x48 with its own label and tap '
        'at ${entry.$1.width.toInt()}x${entry.$1.height.toInt()} '
        'dpr=${entry.$2}',
        (tester) async {
          tester.view.physicalSize = entry.$1;
          tester.view.devicePixelRatio = entry.$2;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final handle = tester.ensureSemantics();
          try {
            await tester.pumpWidget(emptyList());
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            final button = find.bySemanticsLabel('Join a Room');
            expect(
              button,
              findsOneWidget,
              reason: 'the join button must be reachable by label',
            );
            final node = tester.getSemantics(button);
            final data = node.getSemanticsData();
            expect(
              data.hasAction(SemanticsAction.tap),
              isTrue,
              reason: 'naming a control must never cost it its action',
            );
            expect(node.rect.width, greaterThanOrEqualTo(minTap));
            expect(node.rect.height, greaterThanOrEqualTo(minTap));
          } finally {
            handle.dispose();
          }
        },
      );
    }
  });
}
