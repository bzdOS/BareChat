// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Windows scenario step "reply" in the wide shell: a message actions menu is
// opened on an incoming bubble, "Reply" is picked, the menu closes with the
// mouse still resting on the Reply item's position, then the composer is
// focused and typed into. Every semantics batch of that sequence must be
// accepted by the engine's ui::AXTree: the spy model (support/
// semantics_update_spy.dart) must report no R1/R3/REACH/LOSS violation, and
// the local ENGINE_NOT_IN_TREE replay below must flag nothing.
//
// Menu gesture: lib/barechat/ui/widgets/message_bubble.dart:859-861
// (onSecondaryTapDown -> _showMenuAt -> showMenu, 'reply' at ~6415). A plain
// primary click does nothing there unless selection mode is on (onTap is
// onMessageTap, chat_view.dart:7758); the 'primary click' test records that.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart' show BCChatFilter;
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';
import 'support/semantics_update_spy.dart';

BCEvent _ev(String id, String from, String body, int ts) => BCEvent(
  id,
  senderId: from == 'me' ? '@me:localhost' : '@bob:localhost',
  senderName: from == 'me' ? 'Me' : 'Bob',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
  status: BCEventStatus.sent,
);

class _Backend extends B3ChatBackend {
  final replies = <String>[];
  @override
  bool get isLoggedIn => true;
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'scn-room', memberCount: 2, isEncrypted: false),
  ];
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    final t = DateTime.now().millisecondsSinceEpoch - 600000;
    return BCMessagesResult([
      _ev(r'$m0', 'bob', 'incoming one', t),
      _ev(r'$m1', 'me', 'outgoing one', t + 1000),
      _ev(r'$m2', 'bob', 'incoming two', t + 2000),
      _ev(r'$m3', 'me', 'outgoing two', t + 3000),
      _ev(r'$m4', 'bob', 'incoming three', t + 4000),
    ], end: '');
  }

  @override
  Future<String?> sendReply(
    String roomId,
    String replyToEventId,
    String text, {
    String? mentionsJson,
  }) async {
    replies.add(text);
    return r'$sent';
  }

  @override
  Future<String?> sendMessage(
    String roomId,
    String body, {
    String? sendToken,
  }) async {
    replies.add(body);
    return r'$sent';
  }
}

/// One finding of the local engine replay.
class EngineFinding {
  EngineFinding(this.batch, this.id, this.text);
  final int batch;
  final int id;
  final String text;
  @override
  String toString() => 'ENGINE_NOT_IN_TREE batch #$batch node $id: $text';
}

/// Replays AccessibilityBridge::CommitUpdates for exactly one condition:
/// (1) CreateRemoveReparentedNodesUpdate: every child that a batch node lists
/// while the tree holds it under another parent is cut from that parent and
/// its whole subtree is destroyed; (2) the batch is walked in GetSubTreeList
/// order and a node that is neither in the tree nor created as a child by an
/// earlier node of the walk is flagged (ax_tree.cc ComputePendingChanges,
/// "will not be in the tree and is not the new root"). The first node of an
/// empty tree is the new root.
class EngineNotInTreeCheck {
  final Map<int, int?> _parent = {};
  final Map<int, List<int>> _kids = {};
  final List<EngineFinding> findings = [];
  int _idx = 0;

  void _destroy(int id) {
    final k = _kids.remove(id);
    _parent.remove(id);
    for (final c in k ?? const <int>[]) {
      _destroy(c);
    }
  }

  void apply(List<SpiedNode> batch) {
    final idx = _idx++;
    final pending = <int, SpiedNode>{for (final n in batch) n.id: n};
    // (1) remove reparented
    for (final n in pending.values) {
      for (final c in n.children) {
        final old = _parent[c];
        if (old == null || old == n.id || !_kids.containsKey(old)) continue;
        _kids[old]!.remove(c);
        _destroy(c);
      }
    }
    // (2) GetSubTreeList order
    final rest = Map<int, SpiedNode>.of(pending);
    final lists = <List<SpiedNode>>[];
    void sub(SpiedNode t, List<SpiedNode> out) {
      out.add(t);
      for (final c in t.children) {
        final p = rest.remove(c);
        if (p != null) sub(p, out);
      }
    }

    while (rest.isNotEmpty) {
      final k = rest.keys.first;
      final t = rest.remove(k)!;
      final l = <SpiedNode>[];
      sub(t, l);
      lists.add(l);
    }
    final ordered = [for (final l in lists.reversed) ...l];
    final created = <int>{};
    var rootMissing = _kids.isEmpty;
    for (final n in ordered) {
      final present = _kids.containsKey(n.id) || created.contains(n.id);
      if (!present) {
        if (rootMissing) {
          rootMissing = false;
        } else {
          findings.add(
            EngineFinding(
              idx,
              n.id,
              'not in the tree and not created by an earlier node '
              '(label="${n.label}" identifier="${n.identifier}" '
              'role=${n.role} flags=${n.flags})',
            ),
          );
        }
      }
      final old = _kids[n.id] ?? const <int>[];
      for (final c in List.of(old)) {
        if (!n.children.contains(c)) _destroy(c);
      }
      _kids[n.id] = List.of(n.children);
      for (final c in n.children) {
        _parent[c] = n.id;
        created.add(c);
      }
    }
  }
}

void main() {
  final spy = SpyTestBinding.ensureInitialized();

  setUpAll(() {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  test('ENGINE_NOT_IN_TREE check flags a node whose parent is not sent', () {
    SpiedNode n(int id, List<int> kids) =>
        SpiedNode(id, 'n$id', '', Rect.zero, kids);
    // Defect present: batch 1 builds 0 -> 1; batch 2 sends node 7 that no
    // parent of the walk lists and that is not in the tree.
    final bad = EngineNotInTreeCheck()
      ..apply([
        n(0, [1]),
        n(1, []),
      ])
      ..apply([n(7, [])]);
    expect(bad.findings.map((f) => f.id), [7]);
    // Defect present, reparent flavour (the 568 analogue): 2 is moved from 1
    // to 3, the engine destroys 2 and its child 5; the batch updates 5 but no
    // node of the batch lists 5 any more -> 5 is not in the tree.
    final reparent = EngineNotInTreeCheck()
      ..apply([
        n(0, [1, 3]),
        n(1, [2]),
        n(2, [5]),
        n(3, []),
        n(5, []),
      ])
      ..apply([
        n(1, []),
        n(3, [2]),
        n(5, []),
      ]);
    expect(reparent.findings.map((f) => f.id), [5]);
    // Defect removed: the parent is in the batch / the subtree is re-sent.
    final good = EngineNotInTreeCheck()
      ..apply([
        n(0, [1]),
        n(1, []),
      ])
      ..apply([
        n(1, [7]),
        n(7, []),
      ]);
    expect(good.findings, isEmpty);
    final goodMove = EngineNotInTreeCheck()
      ..apply([
        n(0, [1, 3]),
        n(1, [2]),
        n(2, [5]),
        n(3, []),
        n(5, []),
      ])
      ..apply([
        n(1, []),
        n(3, [2]),
        n(2, [5]),
        n(5, []),
      ]);
    expect(goodMove.findings, isEmpty);
  });

  Future<void> run(
    WidgetTester tester, {
    required bool wide,
    required int button,
    bool moveToComposerBeforeTyping = false,
    bool expectMenu = true,
  }) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final handle = tester.ensureSemantics();
      SharedPreferences.setMockInitialValues({
        'whats_new_seen_version': 'test-version',
      });
      await AppSettings.init(loadWebConfigFile: false);
      await AppState().setRoomListFilter(BCChatFilter.all.name);
      RecordPlatform.instance = B3NoopRecordPlatform();
      final backend = _Backend();
      BareChatBackend.injectTestBackend(backend);
      addTearDown(BareChatBackend.resetBackend);
      tester.view.physicalSize = wide
          ? const Size(1400, 900)
          : const Size(500, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime.now().millisecondsSinceEpoch;
      BareChatBackend().syncStoreForTest.merge([
        BCRoom(
          '!r:localhost',
          name: 'scn-room',
          memberCount: 2,
          latestEvent: _ev(r'$m4', 'bob', 'incoming three', now),
          latestEventTime: now,
        ),
      ]);
      final router = GoRouter(
        routes: AppRoutes.routes,
        initialLocation: '/bc/rooms',
      );
      await tester.pumpWidget(
        MaterialApp.router(
          locale: const Locale('en'),
          // The app's theme sets floating snack bars (config/themes.dart:247);
          // a snack bar with a margin asserts without it.
          theme: ThemeData(
            snackBarTheme: const SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
            ),
          ),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          routerConfig: router,
        ),
      );
      Future<void> frames(int n, [int ms = 16]) async {
        for (var i = 0; i < n; i++) {
          await tester.pump(Duration(milliseconds: ms));
        }
      }

      await frames(30, 120);
      if (wide) expect(find.byType(ShellFrame), findsOneWidget);
      if (wide) {
        await tester.tap(find.text('scn-room').first);
      } else {
        router.go('/bc/rooms/${Uri.encodeComponent('!r:localhost')}');
      }
      await frames(40, 120);
      expect(find.text('incoming two'), findsWidgets);

      final start = spy.model.violations.length;
      final startBatch = spy.recorded.length;
      final startEngine = spy.model.engineViolations.length;
      final log = <String>[];

      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final bubble = find.ancestor(
        of: find.text('incoming two'),
        matching: find.byType(BCMessageBubble),
      );
      expect(bubble, findsOneWidget);
      // Not on the message text: its SelectionArea takes a right-click for
      // itself (measured: a secondary tap at the text opens no menu, one at
      // the bubble's bottom strip, the time row, does).
      final br = tester.getRect(bubble);
      final bubblePos = Offset(br.center.dx, br.bottom - 5);
      await g.addPointer(location: const Offset(5, 5));
      await g.moveTo(bubblePos);
      await frames(10);
      await tester.tapAt(
        bubblePos,
        buttons: button,
        kind: PointerDeviceKind.mouse,
      );
      await frames(25);
      final reply = find.text('Reply');
      if (!expectMenu) {
        log.add('menu shown: ${reply.evaluate().isNotEmpty}');
        expect(reply, findsNothing, reason: 'a primary click opens no menu');
        // ignore: avoid_print
        print('REPLY_MENU primary click: no menu\n${log.join('\n')}');
        await tester.pumpWidget(const SizedBox());
        BareChatBackend.resetBackend();
        handle.dispose();
        await g.removePointer();
        return;
      }
      expect(reply, findsOneWidget, reason: 'the actions menu must be open');
      final replyPos = tester.getCenter(reply);
      await g.moveTo(replyPos);
      await frames(5);
      await g.down(replyPos);
      await g.up();
      // The pointer rests on replyPos while the menu closes.
      await frames(40);
      expect(find.text('Reply'), findsNothing, reason: 'menu must be closed');
      if (moveToComposerBeforeTyping) {
        await g.moveTo(tester.getCenter(find.byKey(ChatKeys.chatComposerField)));
        await frames(5);
        // Hover long enough for the tip to show (500 ms dwell), 16 ms steps.
        await frames(45);
        const tip = 'Press Enter to send as reply · Press Esc to cancel reply';
        expect(
          find.text(tip),
          findsOneWidget,
          reason: 'sighted users still get the tip on hover while replying',
        );
        // The screen reader still gets the same text: read it from the
        // semantics tree (a node's tooltip, hint or label).
                final carriers = <String>[];
        void visit(SemanticsNode n) {
          final d = n.getSemanticsData();
          if (d.tooltip.contains(tip) ||
              d.hint.contains(tip) ||
              d.label.contains(tip)) {
            carriers.add('node ${n.id} (${n.rect})');
          }
          n.visitChildren((c) {
            visit(c);
            return true;
          });
        }

        var top = tester.getSemantics(find.byKey(ChatKeys.chatComposerField));
        while (top.parent != null) {
          top = top.parent!;
        }
        visit(top);
        expect(
          carriers,
          isNotEmpty,
          reason: 'the reply hint must stay in the semantics tree',
        );
        // ignore: avoid_print
        print('HINT carried by: ${carriers.join(', ')}');
      }
      final field = find.byKey(ChatKeys.chatComposerField);
      expect(field, findsOneWidget);
      await tester.tap(field);
      await frames(10);
      await tester.enterText(field, 'twelve chars');
      await frames(10);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await frames(60);

      final spyV = spy.model.violations
          .sublist(start)
          .where(
            (v) =>
                v.rule == 'REACH' ||
                v.rule == 'R1' ||
                v.rule == 'R3' ||
                v.rule == 'LOSS',
          )
          .map((v) => v.toString())
          .toList();
      final engineV = spy.model.engineViolations
          .sublist(startEngine)
          .map((v) => v.toString())
          .toList();
      final mine = EngineNotInTreeCheck();
      // Replay from the first batch so the tree starts empty like the engine.
      for (final b in spy.recorded.sublist(0)) {
        mine.apply(b);
      }
      final mineV = mine.findings
          .where((f) => f.batch >= startBatch)
          .map((f) => f.toString())
          .toList();
      // ignore: avoid_print
      print(
        'REPLY_MENU wide=$wide button=$button batches=${spy.recorded.length - startBatch}\n'
        'spy violations: ${spyV.length}\n${spyV.join('\n')}\n'
        'model engineViolations: ${engineV.length}\n${engineV.join('\n')}\n'
        'ENGINE_NOT_IN_TREE: ${mineV.length}\n${mineV.join('\n')}\n'
        'replies sent: ${backend.replies}',
      );
      for (final f in mine.findings.where((f) => f.batch >= startBatch)) {
        // Diagnostic: what changed in the rejected batch, with the parent of
        // every changed node before and after (the tree as the framework had
        // committed it, i.e. the replay of all earlier batches).
        final latest = <int, SpiedNode>{};
        for (var i = 0; i < f.batch; i++) {
          for (final n in spy.recorded[i]) {
            latest[n.id] = n;
          }
        }
        int? parentIn(Map<int, SpiedNode> m, int id) {
          for (final n in m.values) {
            if (n.children.contains(id)) return n.id;
          }
          return null;
        }

        final batch = spy.recorded[f.batch];
        final after = Map<int, SpiedNode>.of(latest)
          ..addEntries(batch.map((n) => MapEntry(n.id, n)));
        final lines = <String>[];
        for (final n in batch) {
          final prev = latest[n.id];
          final pb = parentIn(latest, n.id);
          final pa = parentIn(after, n.id);
          final kidsChanged =
              prev != null && prev.children.join(',') != n.children.join(',');
          if (prev == null || pb != pa || kidsChanged) {
            lines.add(
              '  node ${n.id} ${prev == null ? "NEW" : "old"} '
              'parent $pb -> $pa label="${n.label}" id="${n.identifier}" '
              'role=${n.role} rect=${n.rect} flags=${n.flags} '
              'children ${prev?.children} -> ${n.children}',
            );
          }
        }
        // ignore: avoid_print
        print('REJECTED BATCH #${f.batch} (${batch.length} nodes), changed:\n'
            '${lines.join('\n')}');
      }
      await g.removePointer();
      await tester.pumpWidget(const SizedBox());
      BareChatBackend.resetBackend();
      handle.dispose();
      expect(spyV, isEmpty);
      expect(mineV, isEmpty);
      expect(engineV, isEmpty);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  testWidgets(
    'wide shell: secondary click menu, Reply, then compose',
    (tester) => run(
      tester,
      wide: true,
      button: kSecondaryMouseButton,
    ),
  );
  testWidgets(
    'wide shell: primary click on a bubble opens no menu',
    (tester) => run(
      tester,
      wide: true,
      button: kPrimaryMouseButton,
      expectMenu: false,
    ),
  );
  testWidgets(
    'wide shell: pointer moved onto the composer before typing',
    (tester) => run(
      tester,
      wide: true,
      button: kSecondaryMouseButton,
      moveToComposerBeforeTyping: true,
    ),
  );
  testWidgets(
    'narrow shell: secondary click menu, Reply, then compose',
    (tester) => run(
      tester,
      wide: false,
      button: kSecondaryMouseButton,
    ),
  );
}
