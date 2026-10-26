// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-037 (task 325 remainder): the room-topic line (capture node 481)
// and the scroll-to-top FAB (capture nodes 327/328).
//
//   * node 481 «Тема комнаты: …» was tappable at 393.5x19.5 -- one text line
//     tall. It must be a full-size (>=48dp) tap target carrying its own name.
//   * node 327 «Прокрутить наверх» was named ONLY by tooltip, and node 328 was
//     its unlabeled actionable inner node. The name must sit on the control's
//     own node and the unlabeled inner must be gone.
//
// The topic widget is reproduced verbatim from chat_view.dart:5361 (BCChatView
// needs a real logged-in backend -- the constraint chat_header_declutter_test
// and chat_view_space_badge_test document). The FAB is the real BCChatList's
// floatingActionButton, scrolled into view.
//
// Node 202 «Обновить» is the chat-list refresh button — removed in this pass
// (task #538, "live sync covers it"), so it is no longer present to capture.

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const minTap = 48.0;

List<SemanticsNode> allNodes(SemanticsNode node) {
  final out = <SemanticsNode>[node];
  node.visitChildren((child) {
    out.addAll(allNodes(child));
    return true;
  });
  return out;
}

/// The room-topic line, reproduced verbatim from chat_view.dart:5361-5376.
Widget topicLine(BuildContext context, {required String topic}) {
  final l10n = L10n.of(context);
  return Tooltip(
    message: l10n.chatViewTapToViewFullTopic,
    child: Semantics(
      button: true,
      label: l10n.chatViewRoomTopicLabel(topic),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () {},
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: ExcludeSemantics(
              child: Text(
                topic,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The room list with enough rows to scroll, so the scroll-to-top FAB (which
/// appears past 200px of scroll) is in the tree to assert on.
Widget chatListManyRooms() {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => BCChatList(
          rooms: List.generate(40, (i) => BCRoom('!$i:s.org', name: 'Room $i')),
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
    await initializeDateFormatting();
  });

  group('REQ-THEME-037: the room topic (capture node 481)', () {
    for (final size in const [Size(1280, 800), Size(400, 900)]) {
      testWidgets('the topic is named, tappable and at least 48 tall at '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: Scaffold(
                body: Builder(
                  builder: (context) => Padding(
                    padding: const EdgeInsets.all(16),
                    child: topicLine(context, topic: 'Test room for snapshots'),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final root =
              tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
          final topic = allNodes(root).where((n) {
            final l = n.getSemanticsData().label;
            return l.contains('Room topic') || l.contains('Тема комнаты');
          }).toList();
          expect(
            topic,
            hasLength(1),
            reason:
                'exactly one node, named by label -- not a named wrapper '
                'around an unnamed one',
          );
          for (final n in topic) {
            expect(
              n.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
              reason: 'naming a control must never cost it its action',
            );
            expect(
              n.rect.height,
              greaterThanOrEqualTo(minTap),
              reason:
                  'the topic line was tappable at 19.5 tall; '
                  'it must clear 48',
            );
          }
        } finally {
          handle.dispose();
        }
      });
    }
  });

  group('REQ-THEME-037: the scroll-to-top FAB (capture nodes 327/328)', () {
    testWidgets(
      'the FAB is named on its own node, full-size, with no unlabeled inner',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(chatListManyRooms());
          await tester.pumpAndSettle();

          // the FAB appears once the list is scrolled past 200px
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -400),
          );
          await tester.pumpAndSettle();

          final root =
              tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
          final fab = allNodes(root).where((n) {
            final l = n.getSemanticsData().label;
            return l.contains('Scroll to top') ||
                l.contains('Прокрутить наверх');
          }).toList();
          expect(
            fab,
            hasLength(1),
            reason:
                'exactly one node, named by label -- not a named wrapper '
                'around an unnamed button',
          );
          for (final n in fab) {
            expect(
              n.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
              reason: 'naming a control must never cost it its action',
            );
            expect(n.rect.width, greaterThanOrEqualTo(minTap));
            expect(n.rect.height, greaterThanOrEqualTo(minTap));
             // Guard: the Semantics node must carry the FAB's own
             // rect, not the whole screen (Flutter->Android bridge bug).
             expect(
               n.rect.width,
               lessThan(tester.view.physicalSize.width),
               reason: 'semantics node must not span the whole screen',
             );
             expect(
               n.rect.height,
               lessThan(tester.view.physicalSize.height),
               reason: 'semantics node must not span the whole screen',
             );
          }

          // node 328: the unlabeled actionable inner node must be gone
          final underFab = <SemanticsNode>[];
          fab.first.visitChildren((child) {
            underFab.add(child);
            return true;
          });
          final unlabeled = underFab.where((n) {
            final d = n.getSemanticsData();
            return (d.hasAction(SemanticsAction.tap) ||
                    d.hasAction(SemanticsAction.longPress)) &&
                d.label.isEmpty;
          }).toList();
          expect(
            unlabeled,
            isEmpty,
            reason:
                'the FAB must not carry an unlabeled actionable inner '
                'node: $unlabeled',
          );
        } finally {
          handle.dispose();
        }
      },
    );
  });
}
