// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-059 (tablet-width follow-up to REQ-PLAT-048, which covered
// devices_page/room_directory/space_browser): BCThreadView had never been
// checked at tablet-class widths for clipping/overflow. Unlike
// room_directory.dart (no DI seam needed — its own try/catch already
// tolerates an uninitialized backend), BCThreadView takes its ChatController
// as a required constructor argument rather than reading BareChatBackend()
// internally, so no seam is needed here either: the same real-widget,
// real-fixture pattern thread_view_scroll_persistence_test.dart already
// established (a ChatController pre-loaded with real m.thread-related
// events, no live backend/network involved) is reused directly.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/thread_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Ephemeral (no dbPath) init — enough for BareChatBackend().userId calls
    // to be safe, mirroring thread_view_scroll_persistence_test.dart's setup.
    await BareChatBackend().init();
  });

  BCEvent event(String id, {String? relatesToRoot, int ts = 0}) => BCEvent(
    id,
    senderId: '@alice:example.org',
    senderName: 'Alice',
    body:
        'reply $id — a message body long enough to wrap across several '
        'lines at any reasonable screen width, so a tablet-width overflow in '
        'the reply list would have real text to clip',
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

  ChatController controllerWithThread(String rootId) {
    final ctrl = ChatController('!room:example.org', BareChatBackend());
    ctrl.events = [
      for (var i = 12; i >= 1; i--)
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

  group('BCThreadView', () {
    // covers: REQ-PLAT-059
    group('REQ-PLAT-059: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final root = event('root', ts: 0);
            final ctrl = controllerWithThread('root');
            await tester.pumpWidget(threadViewOf(ctrl, root));
            await tester.pumpAndSettle();

            expect(find.byType(BCThreadView), findsOneWidget);
            expect(tester.takeException(), isNull);

            // ChatController starts a Timer.periodic self-destruct ticker in its
            // constructor (REQ-E2EE-010). flutter_test's pending-timer invariant
            // runs BEFORE addTearDown callbacks fire (unlike a plain test()), so
            // addTearDown(ctrl.dispose) is too late here — dispose explicitly
            // after the last assertion instead.
            ctrl.dispose();
          },
        );
      }
    });
  });
}
