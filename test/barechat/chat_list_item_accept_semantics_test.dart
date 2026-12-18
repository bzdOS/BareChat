// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The invite row's Accept action must be its own named semantics node with
// the accept tap action. The merged invite row node carries onInviteInfo, so
// activating the row action opens invite info instead of accepting; the
// scenario's accept needle activates the semantics action, not a pointer tap
// on the button text.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  setUp(() async {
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
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.joinRoom(any())).thenAnswer((_) async {});
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  Widget app() {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => BCChatList(
            isLoggedIn: true,
            rooms: [
              BCRoom(
                '!inv:example.org',
                name: 'Invited room',
                membership: BCMembership.invite,
              ),
            ],
          ),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (c, s) => const Scaffold(body: Text('login')),
        ),
      ],
    );
    return MaterialApp.router(
      locale: const Locale('en'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  testWidgets('invite Accept node tap action accepts the invite', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final handle = tester.ensureSemantics();
    try {
      // The deferred locale bundle loads on the real event loop.
      await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();

      final l10n = L10n.of(tester.element(find.byType(BCChatList)));
      final acceptLabel = l10n.accept.toLowerCase();

      final owner = tester.binding.pipelineOwner.semanticsOwner!;
      final root = owner.rootSemanticsNode!;
      final dump = <String>[];
      SemanticsNode? acceptNode;
      void walk(SemanticsNode n) {
        final d = n.getSemanticsData();
        dump.add(
          'node ${n.id} button=${d.flagsCollection.isButton} '
          'tap=${d.hasAction(SemanticsAction.tap)} label="${d.label}"',
        );
        if (acceptNode == null &&
            d.label.toLowerCase().contains(acceptLabel)) {
          acceptNode = n;
        }
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }

      walk(root);
      debugPrint('ACCEPT-SEMANTICS-DUMP:\n${dump.join('\n')}');

      expect(
        acceptNode,
        isNotNull,
        reason:
            'no semantics node mentions "$acceptLabel":\n${dump.join('\n')}',
      );

      // Activate the way the Linux ATK `act accept` does: the node's semantics
      // tap action. On the merged invite row this is onInviteInfo, not accept.
      owner.performAction(acceptNode!.id, SemanticsAction.tap);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      verify(() => mock.joinRoom('!inv:example.org')).called(1);
    } finally {
      handle.dispose();
    }
  });
}
