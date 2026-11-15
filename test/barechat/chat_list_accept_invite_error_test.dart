// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Accepting an invite that fails must tell the user in words, in their
// language, what happened and what to do — not the raw exception text.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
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
    when(() => mock.joinRoom(any())).thenThrow(Exception('Join room failed'));
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  Widget app(Locale? locale) {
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
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  for (final loc in [const Locale('en'), const Locale('ru')]) {
    testWidgets('failed accept shows a localized message (${loc.languageCode})', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // The deferred locale bundle loads on the real event loop.
      await tester.runAsync(() => L10n.delegate.load(loc));
      await tester.pumpWidget(app(loc));
      await tester.pumpAndSettle();

      final l10n = L10n.of(tester.element(find.byType(BCChatList)));
      final logged = <String>[];
      final previous = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logged.add(message);
      };
      try {
        await tester.tap(find.text(l10n.accept));
        await tester.pumpAndSettle();
      } finally {
        debugPrint = previous;
      }

      expect(
        logged.any(
          (m) =>
              m.contains('accept invite !inv:example.org failed') &&
              m.contains('Join room failed'),
        ),
        isTrue,
        reason: 'the cause must reach the log; got $logged',
      );
      expect(find.text(l10n.inviteAcceptFailed), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('failed'), findsNothing,
          reason: 'no raw backend text');
    });
  }
}
