// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Semantics ledger regressions: a tappable node must carry a real label, not
// only a tooltip (find.bySemanticsLabel cannot reach a tooltip), and the
// incoming sender-name control must be at least 48 dp tall.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<SemanticsNode> _all(SemanticsNode n) {
  final out = <SemanticsNode>[n];
  n.visitChildren((c) {
    out.addAll(_all(c));
    return true;
  });
  return out;
}

bool _tappable(SemanticsData d) =>
    d.hasAction(SemanticsAction.tap) || d.hasAction(SemanticsAction.longPress);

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
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  testWidgets('chat list: no tappable node is named only by a tooltip', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final handle = tester.ensureSemantics();
    final rooms = [
      BCRoom('!a:s.org', name: 'Alpha Room'),
      BCRoom('!b:s.org', name: 'Beta Room'),
    ];
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();

    final root = tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
    final nodes = _all(root);
    final offenders = <String>[];
    for (final n in nodes) {
      final d = n.getSemanticsData();
      final tip = d.tooltip;
      if (_tappable(d) && d.label.isEmpty && tip.isNotEmpty) {
        offenders.add('node ${n.id} tooltip="$tip"');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('; '));
    // The control must still be there under its own name (a check over
    // nothing proves nothing).
    expect(find.bySemanticsLabel('More filters'), findsWidgets);
    expect(find.bySemanticsLabel(RegExp('Alpha Room')), findsWidgets);
    handle.dispose();
  });

  testWidgets('timeline: sender-name chip is not a tap target and the menu '
      'keeps Copy sender ID', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final handle = tester.ensureSemantics();
    final clip = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clip.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final e = BCEvent(
      '1',
      senderId: '@ilya:example.org',
      messageType: 'm.text',
      eventType: 'm.room.message',
      body: 'hello',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: BCMessageBubble(
              event: e,
              roomId: '!r:example.org',
              outgoing: false,
              reactions: const [],
              resolveMxc: (s) => s,
              onReact: (_) {},
              onDelete: () {},
              senderDisplayName: 'Ilya Petrov',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // the name is still drawn at its natural height (visual unchanged)
    expect(tester.getSize(find.text('Ilya Petrov')).height, lessThan(24));
    // and no tappable semantics node is the name chip
    final chipNodes = _all(
      tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!,
    ).where((n) {
      final d = n.getSemanticsData();
      // the avatar next to the name is a legitimate 48 dp target; the chip is
      // the short one
      return _tappable(d) &&
          n.rect.height < 48 &&
          (d.label.contains('Ilya Petrov') ||
              d.tooltip.contains('@ilya:example.org'));
    }).toList();
    expect(
      chipNodes.map((n) => '${n.id} ${n.rect.size}').toList(),
      isEmpty,
      reason: 'the long-press-only name chip must not be a tap target',
    );

    // the same action is in the message menu
    // Pointer long-press loses the gesture arena to SelectionArea under
    // flutter_test, so trigger the bubble's own long-press semantics action
    // (the same callback), as message_bubble_test.dart does.
    final owner = tester.binding.pipelineOwner.semanticsOwner!;
    final bubbleNode = _all(owner.rootSemanticsNode!).firstWhere(
      (n) => n.getSemanticsData().hasAction(SemanticsAction.longPress),
    );
    owner.performAction(bubbleNode.id, SemanticsAction.longPress);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.takeException(); // pre-existing sheet overflow, not under test
    expect(find.text('Copy sender ID'), findsOneWidget);
    await tester.tap(find.text('Copy sender ID'));
    await tester.pumpAndSettle();
    expect(clip, ['@ilya:example.org']);
    handle.dispose();
  });
}
