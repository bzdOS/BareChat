// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// On Windows the UI Automation tree of an open chat collapsed to the bare
// FLUTTERVIEW pane right after a new event landed. Suspected cause: a
// semantics node that stays in the tree but changes its PARENT in one update
// (the engine's ui::AXTree rejects that and keeps a broken tree). This test
// walks the live semantics tree after every pump, records node id -> parent id,
// and requires that, while a new event lands in the open chat (incoming,
// incoming that opens a day divider, one that moves the read marker, an own
// send), no node that stays in the tree changes its parent. The engine-rule
// model of the update stream (AxTreeModel) must also report no violation.
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'b3_chat_view_harness.dart';
import 'support/semantics_update_spy.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

const _room = '!r:localhost';

BCEvent _msg(
  String id,
  String body,
  int ts, {
  String from = '@bob:localhost',
}) => BCEvent(
  id,
  senderId: from,
  senderName: from == '@bob:localhost' ? 'Bob' : 'Me',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
);

class _Backend extends B3ChatBackend {
  _Backend(this.history);
  final List<BCEvent> history; // newest first
  final List<BCSyncResult> queue = [];
  final List<String> sent = [];

  @override
  bool get isLoggedIn => true;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(history, end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async => const {};
  @override
  Future<BCSyncResult?> syncPoll() async =>
      queue.isEmpty ? null : queue.removeAt(0);
  @override
  Future<String?> sendMessage(
    String roomId,
    String body, {
    String? sendToken,
  }) async {
    sent.add(body);
    return '\$sent${sent.length}';
  }

  /// A sticker's send call returns when this completes. A plain double has no
  /// typed send, so the `m.sticker` event arrives as a call event.
  final stickerAnswer = Completer<String?>();
  @override
  Future<Map<String, dynamic>?> prepareStickerMedia(
    String roomId,
    String mxcUrl,
  ) async => {
    'url': mxcUrl,
    'info': {'mimetype': 'image/png'},
  };
  @override
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  ) => stickerAnswer.future;
}

class _Frame {
  _Frame(this.parent, this.label);
  final Map<int, int> parent;
  final Map<int, String> label;
}

_Frame _snapshot(WidgetTester tester) {
  final parent = <int, int>{};
  final label = <int, String>{};
  final root =
      tester.binding.renderViews.first.owner?.semanticsOwner?.rootSemanticsNode;
  void walk(SemanticsNode n, int p) {
    parent[n.id] = p;
    label[n.id] = '${n.label}|${n.value}|${n.identifier}'.replaceAll('\n', ' ');
    n.visitChildren((c) {
      walk(c, n.id);
      return true;
    });
  }

  if (root != null) walk(root, -1);
  return _Frame(parent, label);
}

void main() {
  final spy = SpyTestBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// Pumps [steps] frames of 100 ms, snapshotting after each; returns the
  /// nodes that stayed in the tree but whose parent differs between two
  /// consecutive frames.
  Future<List<String>> pumpAndDiff(
    WidgetTester tester,
    _Frame start,
    int steps,
    List<int> nodeCount,
  ) async {
    final out = <String>[];
    var prev = start;
    for (var i = 0; i < steps; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      final cur = _snapshot(tester);
      for (final e in cur.parent.entries) {
        final was = prev.parent[e.key];
        if (was != null && was != e.value) {
          out.add(
            'frame $i: node ${e.key} "${cur.label[e.key]}" parent '
            '$was "${prev.label[was]}" -> ${e.value} "${cur.label[e.value]}"',
          );
        }
      }
      nodeCount.add(cur.parent.length);
      prev = cur;
    }
    return out;
  }

  Future<(_Backend, SemanticsHandle)> open(
    WidgetTester tester,
    List<BCEvent> history,
  ) async {
    final backend = _Backend(history);
    final handle = tester.ensureSemantics();
    // As pumpB3ChatView, but with the app theme's floating snackbars: the
    // "message sent" toast has a margin, which asserts on a fixed snackbar.
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          snackBarTheme: const SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
          ),
        ),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _room),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await BareChatBackend().startSync();
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return (backend, handle);
  }

  Future<void> runScenario(
    WidgetTester tester,
    String name,
    List<BCEvent> history,
    Future<void> Function(_Backend) trigger,
  ) async {
    final (backend, handle) = await open(tester, history);
    expect(find.byType(BCChatView), findsOneWidget);
    final before = _snapshot(tester);
    expect(
      before.parent.length,
      greaterThan(10),
      reason: 'the open chat has a populated semantics tree',
    );
    spy.model.violations.clear();
    await trigger(backend);
    final counts = <int>[];
    final reparented = await pumpAndDiff(tester, before, 40, counts);
    final bad = spy.model.violations.map((v) => v.toString()).toList();
    // ignore: avoid_print
    print(
      '$name: nodes before=${before.parent.length} after-min='
      '${counts.reduce((a, b) => a < b ? a : b)} max='
      '${counts.reduce((a, b) => a > b ? a : b)} reparented=${reparented.length} '
      'violations=${bad.length} '
      '${[
        for (final r in ['R1', 'R2', 'R3', 'R4', 'REACH']) '$r=${spy.model.byRule(r).length}',
      ].join(' ')}',
    );
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
    handle.dispose();
    expect(
      reparented,
      isEmpty,
      reason: '$name: nodes that changed parent:\n${reparented.join('\n')}',
    );
    expect(
      bad,
      isEmpty,
      reason: '$name: engine-rule violations:\n${bad.join('\n')}',
    );
  }

  final now = DateTime.now().millisecondsSinceEpoch;
  List<BCEvent> history() => [
    _msg('\$m2', 'second', now - 2000),
    _msg('\$m1', 'first from me', now - 3000, from: '@me:localhost'),
    _msg('\$m0', 'hello', now - 4000),
  ];

  BCSyncResult incoming(List<BCEvent> evs, {String? fullyRead}) => BCSyncResult(
    'b',
    rooms: [
      BCRoom(
        _room,
        name: 'Room',
        memberCount: 2,
        latestEvent: evs.last,
        latestEventTime: evs.last.originServerTs,
        newEvents: evs,
        fullyRead: fullyRead,
      ),
    ],
  );

  testWidgets('incoming message from the peer reparents no semantics node', (
    tester,
  ) async {
    await runScenario(tester, 'incoming', history(), (b) async {
      b.queue.add(incoming([_msg('\$m3', 'new from bob', now)]));
    });
  });

  testWidgets(
    'incoming message after a day gap (day divider) reparents no node',
    (tester) async {
      const day = 24 * 3600 * 1000;
      final old = [
        _msg('\$m2', 'second', now - 2 * day + 2000),
        _msg(
          '\$m1',
          'first from me',
          now - 2 * day + 1000,
          from: '@me:localhost',
        ),
        _msg('\$m0', 'hello', now - 2 * day),
      ];
      await runScenario(tester, 'day-divider', old, (b) async {
        b.queue.add(incoming([_msg('\$m3', 'a day later', now)]));
      });
    },
  );

  testWidgets('incoming message plus a moved read marker reparents no node', (
    tester,
  ) async {
    await runScenario(tester, 'read-marker', history(), (b) async {
      b.queue.add(
        incoming([_msg('\$m3', 'new from bob', now)], fullyRead: '\$m1'),
      );
    });
  });

  testWidgets('two incoming messages in a row reparent no node', (
    tester,
  ) async {
    await runScenario(tester, 'two-incoming', history(), (b) async {
      b.queue.add(
        incoming([_msg('\$m3', 'one', now), _msg('\$m4', 'two', now + 1000)]),
      );
    });
  });

  testWidgets('sending an own message reparents no node', (tester) async {
    await runScenario(tester, 'own-send', history(), (b) async {
      await tester.enterText(find.byType(TextField).last, 'my reply');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.testTextInput.receiveAction(TextInputAction.send);
    });
  });

  // The sync copy of an own sticker can reach the timeline before the send
  // call returns its id. The sticker was then in the list twice, two rows with
  // one id and one GlobalKey, and the window's accessibility tree was rebuilt
  // on every frame after it (the Windows lane's next steps failed).
  testWidgets('own sticker whose sync copy arrives first shows one row and '
      'reparents no node', (tester) async {
    const stickerId = r'$sticker1';
    await AppState().addRecentSticker('mxc://localhost/sticker');
    final (backend, handle) = await open(tester, history());
    expect(find.byType(BCChatView), findsOneWidget);

    // The user picks the sticker; the send call has not returned yet. Each
    // step is a few frames: the menu closes before the sheet is pushed.
    Future<void> frames(int n) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.tap(findGlyph(BCIcons.smile));
    await frames(5);
    await tester.tap(find.byKey(ChatKeys.chatComposerStickerEntry));
    await frames(10);
    await tester.tap(find.byTooltip('Send sticker').first);
    await frames(10);

    // The sync copy lands first.
    backend.queue.add(
      incoming([
        BCEvent(
          stickerId,
          senderId: '@me:localhost',
          senderName: 'Me',
          eventType: 'm.sticker',
          messageType: 'm.sticker',
          body: 'Sticker',
          originServerTs: now + 1000,
          content: {
            'url': 'mxc://localhost/sticker',
            'info': {'mimetype': 'image/png'},
          },
        ),
      ]),
    );
    // SyncUseCase drains one poll on start, then falls back to a 2s safety
    // timer when no wake source is present (prod: Rust wake; this fake has
    // none) — lib/barechat/domain/sync_usecase.dart:542-548.
    await frames(25);
    expect(
      find.byKey(const ValueKey<String>(stickerId)),
      findsOneWidget,
      reason: 'the sync copy of the sticker is a row of the list',
    );

    // Now the send call returns.
    final before = _snapshot(tester);
    spy.model.violations.clear();
    backend.stickerAnswer.complete(stickerId);
    final counts = <int>[];
    final reparented = await pumpAndDiff(tester, before, 40, counts);
    final bad = spy.model.violations.map((v) => v.toString()).toList();
    final rows = find
        .byKey(const ValueKey<String>(stickerId))
        .evaluate()
        .length;
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
    handle.dispose();
    expect(rows, 1, reason: 'one row for the sticker, not two');
    expect(
      reparented,
      isEmpty,
      reason: 'nodes that changed parent:\n${reparented.join('\n')}',
    );
    expect(bad, isEmpty, reason: 'engine-rule violations:\n${bad.join('\n')}');
  });
}
